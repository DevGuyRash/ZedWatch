//! A disposable loopback multiplayer session: dedicated server, private Xvfb display, and a
//! headless game client, each with its own cache. Fixture mods inside the caches read
//! sequence-numbered command files and print `[ZWLAB]` lines that the lab parses.

use crate::{game, package};
use anyhow::{Context, Result, bail};
use serde::Serialize;
use std::fs::File;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::net::UdpSocket;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::time::{Duration, Instant};

pub const CLIENT_FIXTURE: &str = "ZedWatchLabClient";
pub const SERVER_FIXTURE: &str = "ZedWatchLabServer";

/// Sandbox for scenarios: no natural population (scenarios place every zombie), no infection
/// so a scenario failure is measured as damage instead of ending the character, daylight start.
const SANDBOX: &str = "SandboxVars = { VERSION = 6, Zombies = 4, StartTime = 2, StarterKit = false,\n\
  ZombieLore = { Speed = 2, Transmission = 4, Mortality = 7, Reanimate = 1 },\n\
  ZombieConfig = { PopulationMultiplier = 0.0, PopulationStartMultiplier = 0.0,\n\
    PopulationPeakMultiplier = 0.0, RespawnHours = 0.0, RedistributeHours = 0.0 } }\n";

/// The world's generation seed: what world generation draws (trees, where basements are put: `Basements`
/// seeds its placement from it) is the same in every session, so a place the lab names is there each time.
const SEED: &str = "zwlab";

#[derive(Serialize)]
struct State {
    owner_pid: u32,
    server_pid: u32,
    display_pid: u32,
    client_pid: u32,
    display: String,
    port: u16,
    evidence: PathBuf,
    /// The mod's code the session plays (package::code_print): a replay says whether it plays the same.
    #[serde(default)]
    code: Option<String>,
}

pub struct Session {
    pub dir: PathBuf,
    server: Child,
    server_stdin: Option<ChildStdin>,
    display: Child,
    client: Option<Child>,
    pub client_log: PathBuf,
    pub server_log: PathBuf,
    client_seq: u64,
    server_seq: u64,
    client_offset: u64,
    /// How much of the client's console is kept in client-full.log (`keep`).
    kept: u64,
    display_name: String,
}

fn free_port() -> Result<u16> {
    Ok(UdpSocket::bind("127.0.0.1:0")?.local_addr()?.port())
}

fn token() -> Result<String> {
    let mut bytes = [0u8; 12];
    File::open("/dev/urandom")?.read_exact(&mut bytes)?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}

/// The terms-of-service acceptance the user already recorded in their own game options.
/// The lab never accepts terms on the user's behalf; it fails if no prior acceptance exists.
fn accepted_terms() -> Result<String> {
    let home = std::env::var_os("HOME").context("HOME")?;
    let options = std::fs::read_to_string(PathBuf::from(home).join("Zomboid/options.ini"))
        .context("read ~/Zomboid/options.ini (launch the game once yourself first)")?;
    options
        .lines()
        .find(|l| l.starts_with("termsOfServiceVersion="))
        .map(|l| format!("{l}\n"))
        .context("accept the game's terms of service in your own game before using the lab")
}

fn install_mods(mods: &Path, package_mod: &Path, fixtures: &[PathBuf]) -> Result<Vec<String>> {
    package::copy_tree(package_mod, &mods.join(package::MOD_ID))?;
    let mut ids = vec![package::MOD_ID.to_string()];
    for fixture in fixtures {
        let name = fixture.file_name().context("fixture name")?;
        package::copy_tree(fixture, &mods.join(name))?;
        ids.push(game::mod_id(fixture)?);
    }
    Ok(ids)
}

/// The client's window: small, as it is drawn in software and the machine is its user's.
/// The lab's client draws as little as the game lets it, so that it costs the machine (and the owner's own game
/// beside it) the least: every option here only changes how the world looks, each at the cheap end of the range the
/// game's own code gives it (zombie.core.Core's options; the labels of MainOptions.lua). Nothing that bears on what the
/// game does is touched: the frame rate, the lighting's updates, physics, ragdolls and zombie updates stay the game's.
const LOW_GRAPHICS: &str = "bloodDecals=0\nmaxTextureSize=1\nmaxVehicleTextureSize=1\n3DGroundItem=false\ncorpseShadows=false\n\
    perfSkybox=2\nperfPuddles=3\nbPerfReflections=false\nfogQuality=1\npuddles=2\nwater=2\nuiRenderFPS=10\n\
    doVideoEffects=false\ndoWindSpriteEffects=false\ndoDoorSpriteEffects=false\nsimpleWeaponTextures=true\nhighResPlacedItems=false\n";
const WIDTH: u32 = 800;
const HEIGHT: u32 = 600;

/// Start Xvfb with `-displayfd` and return the child plus its display name.
fn start_display(log: &Path) -> Result<(Child, String)> {
    let mut fds = [0; 2];
    if unsafe { libc_pipe(fds.as_mut_ptr()) } != 0 {
        bail!("pipe failed");
    }
    let (read, write) = unsafe { (OwnedFd::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1])) };
    let write_fd = write.as_raw_fd();
    let mut command = Command::new("Xvfb");
    command
        .args(["-displayfd", &write_fd.to_string(), "-screen", "0", &format!("{WIDTH}x{HEIGHT}x24"), "-nolisten", "tcp"])
        .stdout(File::create(log)?)
        .stderr(Stdio::from(File::options().append(true).open(log)?));
    // The write end must survive exec; clear CLOEXEC on it for the child only.
    unsafe {
        use std::os::unix::process::CommandExt;
        command.pre_exec(move || {
            if fcntl_clear_cloexec(write_fd) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    die_with_parent(&mut command);
    let child = command.spawn().context("start Xvfb")?;
    drop(write);
    let mut reader = BufReader::new(File::from(read));
    let mut line = String::new();
    reader.read_line(&mut line)?;
    let number = line.trim();
    if number.is_empty() {
        bail!("Xvfb did not report a display");
    }
    Ok((child, format!(":{number}")))
}

unsafe extern "C" {
    #[link_name = "pipe"]
    fn libc_pipe(fds: *mut i32) -> i32;
    fn fcntl(fd: i32, cmd: i32, ...) -> i32;
    fn prctl(option: i32, arg2: u64, ...) -> i32;
}

/// Have the kernel terminate a child if the lab process dies first (PR_SET_PDEATHSIG), so an
/// interrupted run never leaves a server, client or display behind.
fn die_with_parent(command: &mut Command) {
    use std::os::unix::process::CommandExt;
    unsafe {
        command.pre_exec(|| {
            const PR_SET_PDEATHSIG: i32 = 1;
            const SIGTERM: u64 = 15;
            if prctl(PR_SET_PDEATHSIG, SIGTERM) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
}

fn fcntl_clear_cloexec(fd: i32) -> i32 {
    const F_SETFD: i32 = 2;
    unsafe { fcntl(fd, F_SETFD, 0) }
}

/// What has been added to `log` since `offset`, which is brought up to its end (`None`: no such file yet), and whether
/// the game has started it anew since: its console log, once it has grown to some megabytes. A shorter log is read
/// from its start.
fn tail(log: &Path, offset: &mut u64) -> Result<Option<(String, bool)>> {
    let Ok(mut file) = File::open(log) else { return Ok(None) };
    let anew = file.metadata()?.len() < *offset;
    if anew {
        *offset = 0;
    }
    file.seek(SeekFrom::Start(*offset))?;
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes)?;
    *offset += bytes.len() as u64;
    Ok(Some((String::from_utf8_lossy(&bytes).into_owned(), anew)))
}

/// Append to `out` what `log` has added since `offset`, read as `tail` reads it (from its start again once it is started
/// anew).
fn keep_into(log: &Path, offset: &mut u64, out: &Path) -> Result<()> {
    if let Some((text, _)) = tail(log, offset)? {
        if !text.is_empty() {
            std::fs::OpenOptions::new().create(true).append(true).open(out)?.write_all(text.as_bytes())?;
        }
    }
    Ok(())
}

/// The line with `needle` near the end of `log`, if there is one.
fn near_end(log: &Path, needle: &str) -> Option<String> {
    const NEAR: u64 = 1 << 20;
    let mut file = File::open(log).ok()?;
    let length = file.metadata().ok()?.len();
    file.seek(SeekFrom::Start(length.saturating_sub(NEAR))).ok()?;
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes).ok()?;
    String::from_utf8_lossy(&bytes).lines().rfind(|l| l.contains(needle)).map(|l| l.trim_end().to_string())
}

impl Session {
    pub fn start(game_dir: &Path, dir: &Path, fixtures: &[PathBuf]) -> Result<Session> {
        if dir.exists() {
            bail!("evidence directory already exists: {}", dir.display());
        }
        std::fs::create_dir_all(dir)?;
        let dir = dir.canonicalize()?;
        let package_mod = package::build(&dir.join("package"))?;

        // Server cache.
        let server_cache = dir.join("server-cache");
        let ids = install_mods(&server_cache.join("mods"), &package_mod, fixtures)?;
        let port = free_port()?;
        let mut udp = free_port()?;
        while udp == port {
            udp = free_port()?;
        }
        let admin = format!("zwadmin{}", &token()?[..6]);
        let password = token()?;
        std::fs::create_dir_all(server_cache.join("Server"))?;
        std::fs::create_dir_all(server_cache.join("Lua"))?;
        std::fs::write(
            server_cache.join("Server/zwlab.ini"),
            format!(
                "DefaultPort={port}\nUDPPort={udp}\nMods={}\nWorkshopItems=\nDoLuaChecksum=false\n\
                 Public=false\nUPnP=false\nOpen=true\nAutoCreateUserInWhiteList=true\nMaxPlayers=4\n\
                 PVP=false\nPauseEmpty=false\nMap=Muldraugh, KY\nPassword=\nRCONPassword=\n\
                 SleepAllowed=false\nSpawnPoint=0,0,0\nBackupsOnStart=false\nBackupsOnVersionChange=false\n\
                 Seed={SEED}\n",
                ids.join(";")
            ),
        )?;
        std::fs::write(server_cache.join("Server/zwlab_SandboxVars.lua"), SANDBOX)?;
        // The server's own console file is flushed per line; redirected stdout is buffered.
        let server_log = server_cache.join("server-console.txt");
        let mut server_command = game::java(game_dir);
        die_with_parent(&mut server_command);
        let mut server = server_command
            .args(["-Xms512m", "-Xmx3072m", "-Djava.awt.headless=true", "-Dzomboid.steam=0"])
            .args(["-cp", ".:projectzomboid.jar", "zombie.network.GameServer"])
            .arg(format!("-cachedir={}", server_cache.display()))
            .args(["-nosteam", "-servername", "zwlab", "-ip", "127.0.0.1"])
            .args(["-port", &port.to_string(), "-udpport", &udp.to_string()])
            .args(["-adminusername", &admin, "-adminpassword", &password])
            .stdin(Stdio::piped())
            .stdout(File::create(dir.join("server.log"))?)
            .stderr(Stdio::from(File::options().append(true).open(dir.join("server.log"))?))
            .spawn()
            .context("start dedicated server")?;
        let server_stdin = server.stdin.take();
        std::fs::write(
            dir.join("session.json"),
            format!("{{\"owner_pid\": {}, \"server_pid\": {}}}\n", std::process::id(), server.id()),
        )?;

        let (display, display_name) = start_display(&dir.join("display.log"))?;
        let mut session = Session {
            dir: dir.clone(),
            server,
            server_stdin,
            display,
            client: None,
            // The game's own console.txt is flushed per line; redirected stdout is block-buffered.
            client_log: dir.join("client-cache/console.txt"),
            server_log,
            client_seq: 0,
            server_seq: 0,
            client_offset: 0,
            kept: 0,
            display_name: display_name.clone(),
        };
        session.wait_log(&session.server_log.clone(), &mut 0, "SERVER STARTED", Duration::from_secs(600))
            .context("server did not start")?;

        // Client cache.
        let client_cache = dir.join("client-cache");
        let ids = install_mods(&client_cache.join("mods"), &package_mod, fixtures)?;
        std::fs::create_dir_all(client_cache.join("Lua"))?;
        std::fs::write(client_cache.join("Lua/zwlab-connect.txt"), format!("127.0.0.1\n{port}\n{admin}\n{password}\n"))?;
        std::fs::write(
            client_cache.join("options.ini"),
            format!(
                "version=8\nwidth={WIDTH}\nheight={HEIGHT}\nfullScreen=false\nborderless=false\ntutorialDone=true\n\
                 doneNewSaveFolder=true\nshowFirstTimeSneakTutorial=false\nshowFirstTimeSearchTutorial=false\nshowSurvivalGuide=false\n{}{}",
                LOW_GRAPHICS,
                accepted_terms()?
            ),
        )?;
        std::fs::write(client_cache.join("mods/reset-mods-42_00.txt"), "disposable lab cache\n")?;
        let menu_mods: String = ids.iter().map(|id| format!("    mod = {id},\n")).collect();
        std::fs::write(client_cache.join("mods/default.txt"), format!("VERSION = 1,\nmods\n{{\n{menu_mods}}}\nmaps\n{{\n}}\n"))?;
        let mut client_command = game::java(game_dir);
        die_with_parent(&mut client_command);
        // ZEDWATCH_GL=software draws the client with Mesa's software renderer on the lab's own cores (llvmpipe), off the
        // graphics card the owner's own game is using: costlier for those two cores, the card left alone.
        if std::env::var("ZEDWATCH_GL").is_ok_and(|v| v == "software") {
            client_command.env("__GLX_VENDOR_LIBRARY_NAME", "mesa").env("LIBGL_ALWAYS_SOFTWARE", "1").env("GALLIUM_DRIVER", "llvmpipe");
        }
        let client = client_command
            .args(["-Xms1024m", "-Xmx4096m", "-Dzomboid.steam=0", "-Djava.awt.headless=true"])
            // Every pause the collector makes, to tell the client's stalls apart: its own, or the game's.
            .arg(format!("-Xlog:gc:file={}:uptime,time", dir.join("client-gc.log").display()))
            .args(["-cp", ".:projectzomboid.jar", "zombie.gameStates.MainScreenState"])
            .arg(format!("-cachedir={}", client_cache.display()))
            .args(["-nosteam", "-nosound", "-novoip", "-modfolders", "mods"])
            .env("DISPLAY", &display_name)
            .env("LP_NUM_THREADS", game::TOOL_THREADS)
            // (Nothing to read: a client left holding the lab's own input could be stopped waiting for it.)
            .stdin(Stdio::null())
            .stdout(File::create(dir.join("client.log"))?)
            .stderr(Stdio::from(File::options().append(true).open(dir.join("client.log"))?))
            .spawn()
            .context("start client")?;
        let state = State {
            owner_pid: std::process::id(),
            server_pid: session.server.id(),
            display_pid: session.display.id(),
            client_pid: client.id(),
            display: display_name,
            port,
            evidence: dir.clone(),
            code: package::code_print().ok(),
        };
        session.client = Some(client);
        std::fs::write(dir.join("session.json"), serde_json::to_string_pretty(&state)? + "\n")?;
        println!("{}", serde_json::to_string(&state)?);
        Ok(session)
    }

    pub fn client_lua(&self) -> PathBuf {
        self.dir.join("client-cache/Lua")
    }

    pub fn server_lua(&self) -> PathBuf {
        self.dir.join("server-cache/Lua")
    }

    fn next_seq(last: &mut u64) -> u64 {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as u64;
        *last = (*last + 1).max(now);
        *last
    }

    pub fn write_command(path: &Path, seq: u64, line: &str) -> Result<()> {
        let tmp = path.with_extension("tmp");
        std::fs::write(&tmp, format!("{seq} {line}\n"))?;
        std::fs::rename(&tmp, path)?;
        Ok(())
    }

    /// Keep all the client writes to its console in `client-full.log` beside it: the game starts its console anew every
    /// few megabytes, so the console alone holds only the last scenarios of a long run.
    fn keep(&mut self) {
        let _ = keep_into(&self.client_log, &mut self.kept, &self.dir.join("client-full.log"));
    }

    /// Send one command to the client fixture and wait for its acknowledgement.
    pub fn client(&mut self, line: &str) -> Result<String> {
        self.keep();
        let seq = Self::next_seq(&mut self.client_seq);
        Self::write_command(&self.client_lua().join("zwlab-client-cmd.txt"), seq, line)?;
        let marker = format!("[ZWLAB] ACK {seq} ");
        let log = self.client_log.clone();
        let mut offset = self.client_offset;
        let found = self.wait_log(&log, &mut offset, &marker, Duration::from_secs(30))
            .with_context(|| format!("client did not acknowledge `{line}`"))?;
        Ok(found)
    }

    /// Send one command to the server fixture and wait for its acknowledgement in the server log.
    pub fn server(&mut self, line: &str) -> Result<String> {
        let seq = Self::next_seq(&mut self.server_seq);
        Self::write_command(&self.server_lua().join("zwlab-server-cmd.txt"), seq, line)?;
        let marker = format!("[ZWLAB-S] ACK {seq} ");
        let log = self.server_log.clone();
        let mut offset = 0;
        self.wait_log(&log, &mut offset, &marker, Duration::from_secs(30))
            .with_context(|| format!("server did not acknowledge `{line}`"))
    }

    /// Write a raw line to the dedicated server console.
    pub fn console(&mut self, line: &str) -> Result<()> {
        let stdin = self.server_stdin.as_mut().context("server console closed")?;
        stdin.write_all(format!("{line}\n").as_bytes())?;
        stdin.flush()?;
        Ok(())
    }

    /// Wait for a line containing `needle` in the client log, starting from the read cursor.
    pub fn wait_client(&mut self, needle: &str, timeout: Duration) -> Result<String> {
        let log = self.client_log.clone();
        let mut offset = self.client_offset;
        let line = self.wait_log(&log, &mut offset, needle, timeout)?;
        self.client_offset = offset;
        Ok(line)
    }

    fn wait_log(&mut self, log: &Path, offset: &mut u64, needle: &str, timeout: Duration) -> Result<String> {
        let deadline = Instant::now() + timeout;
        let mut carry = String::new();
        let mut lost = false;
        loop {
            if let Some((text, anew)) = tail(log, offset)? {
                lost |= anew;
                carry.push_str(&text);
                while let Some(end) = carry.find('\n') {
                    let line: String = carry.drain(..=end).collect();
                    if line.contains(needle) {
                        *offset -= carry.len() as u64;
                        return Ok(line.trim_end().to_string());
                    }
                }
            }
            // What the log held last as it was started anew is only in the process's output.
            if lost && let Some(line) = near_end(&self.dir.join("client.log"), needle) {
                return Ok(line);
            }
            self.check_alive()?;
            if Instant::now() > deadline {
                bail!("timed out waiting for `{needle}` in {}", log.display());
            }
            std::thread::sleep(Duration::from_millis(150));
        }
    }

    fn check_alive(&mut self) -> Result<()> {
        if let Some(status) = self.server.try_wait()? {
            bail!("server exited: {status}");
        }
        if let Some(client) = self.client.as_mut()
            && let Some(status) = client.try_wait()?
        {
            bail!("client exited: {status}");
        }
        Ok(())
    }

    /// Wait until the fixture reports READY in game. The loading screen polls
    /// `Mouse.isButtonDown(0)` once per (software-rendered, slow) frame, so the lab holds a
    /// press on its own private display for longer than one frame until the player spawns.
    pub fn wait_ready(&mut self, timeout: Duration) -> Result<String> {
        let deadline = Instant::now() + timeout;
        let display = self.display_name.clone();
        loop {
            if let Ok(line) = self.wait_client("[ZWLAB] READY", Duration::from_secs(5)) {
                return Ok(line);
            }
            if Instant::now() > deadline {
                bail!("client never reached the game");
            }
            let loaded = std::fs::read_to_string(&self.client_log)
                .map(|t| t.contains("exit zombie.gameStates.LoadingQueueState"))
                .unwrap_or(false);
            if loaded {
                let _ = Command::new("xdotool").env("DISPLAY", &display).args(["mousemove", &(WIDTH / 2).to_string(), &(HEIGHT / 2).to_string(), "mousedown", "1"]).status();
                std::thread::sleep(Duration::from_millis(1500));
                let _ = Command::new("xdotool").env("DISPLAY", &display).args(["mouseup", "1"]).status();
            }
        }
    }

    /// Hold a key on the private display for `hold` (xdotool key names, e.g. "w", "Insert").
    pub fn press(&self, key: &str, hold: Duration) -> Result<()> {
        let run = |args: &[&str]| Command::new("xdotool").env("DISPLAY", &self.display_name).args(args).status();
        run(&["mousemove", &(WIDTH * 7 / 10).to_string(), &(HEIGHT / 3).to_string()])?;
        run(&["keydown", key])?;
        std::thread::sleep(hold);
        run(&["keyup", key])?;
        Ok(())
    }

    pub fn wait_forever(&mut self) -> Result<()> {
        loop {
            self.check_alive()?;
            std::thread::sleep(Duration::from_secs(1));
        }
    }
}

fn stop(child: &mut Child, grace: Duration) {
    if child.try_wait().ok().flatten().is_some() {
        return;
    }
    unsafe { kill(child.id() as i32, 15) };
    let deadline = Instant::now() + grace;
    while Instant::now() < deadline {
        if child.try_wait().ok().flatten().is_some() {
            return;
        }
        std::thread::sleep(Duration::from_millis(200));
    }
    let _ = child.kill();
    let _ = child.wait();
}

unsafe extern "C" {
    fn kill(pid: i32, sig: i32) -> i32;
}

impl Drop for Session {
    fn drop(&mut self) {
        if let Some(client) = self.client.as_mut() {
            stop(client, Duration::from_secs(10));
        }
        let _ = self.console("quit");
        let deadline = Instant::now() + Duration::from_secs(30);
        while Instant::now() < deadline && self.server.try_wait().ok().flatten().is_none() {
            std::thread::sleep(Duration::from_millis(250));
        }
        stop(&mut self.server, Duration::from_secs(10));
        stop(&mut self.display, Duration::from_secs(5));
    }
}

/// Terminate a session recorded in `session.json` (used when the owner was killed).
pub fn stop_recorded(dir: &Path) -> Result<()> {
    let text = std::fs::read_to_string(dir.join("session.json"))?;
    let value: serde_json::Value = serde_json::from_str(&text)?;
    let pids: Vec<i32> = ["owner_pid", "client_pid", "server_pid", "display_pid"]
        .iter()
        .filter_map(|key| value[*key].as_i64().map(|p| p as i32))
        .collect();
    for pid in &pids {
        unsafe { kill(*pid, 15) };
    }
    let deadline = Instant::now() + Duration::from_secs(20);
    while Instant::now() < deadline && pids.iter().any(|p| unsafe { kill(*p, 0) } == 0) {
        std::thread::sleep(Duration::from_millis(250));
    }
    for pid in &pids {
        unsafe { kill(*pid, 9) };
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_console_log_started_anew_is_read_from_its_start() {
        let dir = std::env::temp_dir().join(format!("zedwatch-tail-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let log = dir.join("console.txt");
        let mut offset = 0;
        let read = |offset: &mut u64| tail(&log, offset).unwrap().unwrap();
        assert_eq!(tail(&log, &mut offset).unwrap(), None);
        std::fs::write(&log, "one\ntwo\n").unwrap();
        assert_eq!(read(&mut offset), ("one\ntwo\n".to_string(), false));
        std::fs::write(&log, "one\ntwo\nthree\n").unwrap();
        assert_eq!(read(&mut offset), ("three\n".to_string(), false));
        // (Shorter than what was read: the game began it again.)
        std::fs::write(&log, "four\n").unwrap();
        assert_eq!(read(&mut offset), ("four\n".to_string(), true));
        assert_eq!(read(&mut offset), (String::new(), false));
        // What was lost with it is found in another log.
        std::fs::write(&log, format!("ACK 1 ok\r\n{}ACK 2 ok\nmore", "x".repeat(2 << 20))).unwrap();
        assert_eq!(near_end(&log, "ACK 1 "), None);
        assert_eq!(near_end(&log, "ACK 2 ").map(|l| l.ends_with("ACK 2 ok")), Some(true));
        assert_eq!(near_end(&dir.join("none"), "ACK 2 "), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn the_whole_console_is_kept_though_the_game_starts_it_anew() {
        let dir = std::env::temp_dir().join(format!("zwlab-keep-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let (log, out) = (dir.join("console.txt"), dir.join("client-full.log"));
        let _ = std::fs::remove_file(&out);
        let mut offset = 0;
        std::fs::write(&log, "first\nsecond\n").unwrap();
        keep_into(&log, &mut offset, &out).unwrap();
        // The game starts its console anew: shorter than what was read.
        std::fs::write(&log, "third\n").unwrap();
        keep_into(&log, &mut offset, &out).unwrap();
        assert_eq!(std::fs::read_to_string(&out).unwrap(), "first\nsecond\nthird\n");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
