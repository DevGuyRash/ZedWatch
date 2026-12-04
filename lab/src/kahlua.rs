//! Running the pure-logic Lua unit tests inside the game's Kahlua interpreter.

use crate::{game, package};
use anyhow::{Context, Result, bail};
use std::path::Path;

/// Compile the Kahlua runner and the facts probe against the game's jar; returns the
/// classpath to run them with.
fn runner(game_dir: &Path) -> Result<String> {
    let root = package::repo_root();
    let classes = root.join("target/kahlua");
    std::fs::create_dir_all(&classes)?;
    let status = game::tool(Path::new("javac"))
        .args(["--release", "25", "-nowarn", "-d"])
        .arg(&classes)
        .arg("-cp")
        .arg(game_dir.join("projectzomboid.jar"))
        .arg(root.join("tools/KahluaRunner.java"))
        .arg(root.join("tools/FactsProbe.java"))
        .status()
        .context("javac is required to host the Kahlua runner")?;
    if !status.success() {
        bail!("javac failed for the lab's Java tools");
    }
    Ok(format!("{}:{}", classes.display(), game_dir.join("projectzomboid.jar").display()))
}

/// The classpath that runs the lab's Java tools against the game's jar (compiling them first).
pub fn classpath(game_dir: &Path) -> Result<String> {
    runner(game_dir)
}

/// Run tools/FactsProbe.java in the game's JVM: the facts the game's own code holds, one per
/// line (see the probe).
pub fn probe(game_dir: &Path) -> Result<String> {
    let classpath = runner(game_dir)?;
    let output = game::tool_java(game_dir).arg("-cp").arg(&classpath).arg("FactsProbe")
        .arg(game_dir.join("media/lua/shared/defines.lua")).output()?;
    if !output.status.success() {
        bail!("the facts probe failed: {}", String::from_utf8_lossy(&output.stderr).lines().next().unwrap_or(""));
    }
    Ok(String::from_utf8_lossy(&output.stdout).into_owned())
}

/// Run the arena (tests/arena/run.lua): whole fights in the hermetic Sim world with
/// ZedWatch's decision code in the loop, under the doom rules, each scenario for `rounds`
/// rounds from round `first` (round 0 as written, later ones reseeded and rearranged). Fails
/// when a scenario survives fewer rounds than tests/arena/baseline.lua records, or, for any
/// other selection of rounds, when any round is lost.
/// Merge rounds the hunt lost into tests/arena/hunted.lua: existing entries (and whether they
/// are marked survived) are kept, new ones are added as not survived, all sorted.
fn record_hunted(found: &[(String, u32)]) -> Result<()> {
    let path = package::repo_root().join("tests/arena/hunted.lua");
    let current = std::fs::read_to_string(&path).unwrap_or_default();
    let mut entries: std::collections::BTreeMap<(String, u32), bool> = std::collections::BTreeMap::new();
    for line in current.lines() {
        let field = |name: &str| -> Option<String> {
            let start = line.find(&format!("{name} = "))? + name.len() + 3;
            let rest = &line[start..];
            let end = rest.find([',', ' ', '}']).unwrap_or(rest.len());
            Some(rest[..end].trim_matches('"').to_string())
        };
        if let (Some(sc), Some(round)) = (field("scenario"), field("round").and_then(|r| r.parse::<u32>().ok())) {
            entries.insert((sc, round), field("survived").is_some_and(|v| v == "true"));
        }
    }
    let before = entries.len();
    for (sc, round) in found {
        entries.entry((sc.clone(), *round)).or_insert(false);
    }
    let mut text = String::from(
        "-- Arrangements the arena's hunt found the brain losing (`zw-lab arena --hunt N`): the\n\
         -- scenario and the round (Arena.variant). Every ratchet run plays them all. They stay\n\
         -- open targets until a change survives one; mark it `survived = true` then, and losing\n\
         -- it again fails the arena.\n\
         return {\n",
    );
    for ((sc, round), survived) in &entries {
        text.push_str(&format!("    {{ scenario = \"{sc}\", round = {round}, survived = {survived} }},\n"));
    }
    text.push_str("}\n");
    std::fs::write(&path, text)?;
    println!("ARENA hunted.lua: {} new, {} in all", entries.len() - before, entries.len());
    Ok(())
}

/// The arena under LuaJIT, where it is installed: the same Lua, some ten times as fast, for working turns. It plays run
/// for run as the game's interpreter does while the decider keeps equals in the order they came in (`Order.sort`: the
/// two runtimes order a bare `table.sort`'s equals each its own way); the game's interpreter confirms before a record
/// changes.
pub fn arena_fast(args: &[String]) -> Result<std::process::Output> {
    arena_fast_in(&package::repo_root().join("tests/arena"), args)
}

/// ... with modules also looked for in `extra` (a replay's generated scenarios).
pub fn arena_fast_in(extra: &std::path::PathBuf, args: &[String]) -> Result<std::process::Output> {
    let root = package::repo_root();
    let modules = package::mod_source().join("common/media/lua/client");
    let quoted: Vec<String> = args.iter().map(|a| format!("{a:?}")).collect();
    let chunk = format!(
        "package.path = {:?} .. package.path; clock = os.clock; ARGS = {{ {} }}; dofile({:?})",
        format!("{}/?.lua;{}/?.lua;{}/?.lua;", modules.display(), root.join("tests/arena").display(), extra.display()),
        quoted.join(", "),
        root.join("tests/arena/run.lua").display().to_string(),
    );
    game::tool(Path::new("luajit")).arg("-e").arg(chunk).output().context("luajit is required for the fast arena")
}

pub fn arena(game_dir: &Path, filter: Option<&str>, trace: &str, rounds: u32, first: u32, weapon: &str, hunt: u32, fast: bool) -> Result<()> {
    let args = [filter.unwrap_or("").to_string(), trace.to_string(), rounds.to_string(), first.to_string(), weapon.to_string(), hunt.to_string()];
    let output = if fast {
        arena_fast(&args)?
    } else {
        let classpath = runner(game_dir)?;
        let root = package::repo_root();
        let modules = package::mod_source().join("common/media/lua/client");
        // The plain arena is played by as many workers as the lab's cores, each scenario by whichever is free (one JVM:
        // KahluaRunner's workers); the hunt and the weapon sweep each run as one.
        let workers = if hunt == 0 && weapon != "classes" && trace.is_empty() { game::tool_core_count() } else { 1 };
        // (Its heap kept to a gigabyte: the interpreters and their fights take tens of megabytes, and left to itself the JVM
        // would let the heap grow to a quarter of the machine's memory, which is its user's.)
        game::tool_java(game_dir)
            .arg("-Xmx1g")
            .arg(format!("-Dzw.workers={workers}"))
            .arg("-cp")
            .arg(&classpath)
            .arg("KahluaRunner")
            .arg(&modules)
            .arg(root.join("tests/arena"))
            .arg("run.lua")
            .args(&args)
            .output()?
    };
    let text = String::from_utf8_lossy(&output.stdout);
    let mut found = Vec::new();
    // Each worker's share of the totals (`ARENA part`), added up here into the scoreboard one worker would print.
    let (mut parts, mut above, mut failed) = (Parts::default(), Vec::new(), Vec::new());
    for line in text.lines().filter(|l| {
        l.starts_with("ARENA ") || l.starts_with("TRACE ") || l.starts_with("WEAPON ") || l.starts_with("HUNTED ")
    }) {
        if let Some(rest) = line.strip_prefix("ARENA part ") {
            parts.add(rest);
            continue;
        }
        if let Some(rest) = line.strip_prefix("ARENA part-above ") {
            above.push(rest.to_string());
            continue;
        }
        if let Some(rest) = line.strip_prefix("ARENA part-failed ") {
            failed.push(rest.to_string());
            continue;
        }
        println!("{line}");
        if let Some(rest) = line.strip_prefix("HUNTED ") {
            let mut parts = rest.split_whitespace();
            if let (Some(sc), Some(round)) = (parts.next(), parts.next().and_then(|r| r.parse::<u32>().ok())) {
                found.push((sc.to_string(), round));
            }
        }
    }
    if parts.workers > 0 {
        println!("ARENA score: {} bites in {} of {} rounds, {} of {} zombies killed ({:.0}%)", parts.bites, parts.bitten, parts.total,
            parts.kills, parts.spawned, if parts.spawned > 0 { 100.0 * parts.kills as f64 / parts.spawned as f64 } else { 0.0 });
        println!("ARENA {}/{} survived", parts.survived, parts.total);
        if !above.is_empty() {
            println!("ARENA above the recorded baseline (raise it in tests/arena/baseline.lua): {}", above.join(", "));
        }
        if !failed.is_empty() {
            bail!("{}{}", if parts.ratchet { "below the recorded baseline: " } else { "not survived: " }, failed.join(", "));
        }
    }
    if hunt > 0 && output.status.success() {
        record_hunted(&found)?;
    }
    if !output.status.success() || !(fast || text.contains("KAHLUA PASS run.lua")) {
        let err = String::from_utf8_lossy(&output.stderr);
        let reason = err
            .lines()
            .find(|l| l.contains("not survived") || l.contains("below the recorded baseline") || l.contains("Exception"))
            .unwrap_or("the arena failed");
        bail!("{reason}");
    }
    Ok(())
}

/// The arena's totals, a worker's share at a time (`ARENA part survived=.. total=.. bites=.. bitten=.. kills=.. spawned=..
/// ratchet=..`).
#[derive(Default)]
struct Parts {
    workers: u32,
    survived: u64,
    total: u64,
    bites: u64,
    bitten: u64,
    kills: u64,
    spawned: u64,
    ratchet: bool,
}

impl Parts {
    fn add(&mut self, line: &str) {
        self.workers += 1;
        for field in line.split_whitespace() {
            let Some((key, value)) = field.split_once('=') else { continue };
            let n = value.parse::<u64>().unwrap_or(0);
            match key {
                "survived" => self.survived += n,
                "total" => self.total += n,
                "bites" => self.bites += n,
                "bitten" => self.bitten += n,
                "kills" => self.kills += n,
                "spawned" => self.spawned += n,
                "ratchet" => self.ratchet = value == "true",
                _ => {}
            }
        }
    }
}

/// Every global the mod's Lua files read must be one the game, Lua or the mod defines (tests/unit/globals.txt): a
/// local function called above where it is defined, or a misspelt name, reads a global that is not there, and in
/// the game that is an error no test in the interpreter alone shows. Read from LuaJIT's bytecode listing; skipped
/// with a note where LuaJIT is not installed.
fn globals() -> Result<()> {
    let root = package::repo_root();
    let allowed: std::collections::BTreeSet<String> = std::fs::read_to_string(root.join("tests/unit/globals.txt"))
        .context("read tests/unit/globals.txt")?
        .lines()
        .filter(|l| !l.starts_with('#'))
        .flat_map(|l| l.split_whitespace().map(str::to_string).collect::<Vec<_>>())
        .collect();
    let dir = package::mod_source().join("common/media/lua/client");
    let mut files: Vec<std::path::PathBuf> = vec![dir.join("ZedWatch_Main.lua")];
    files.extend(std::fs::read_dir(dir.join("ZedWatch"))?.filter_map(|e| e.ok().map(|e| e.path())).filter(|p| p.extension().is_some_and(|x| x == "lua")));
    files.sort();
    // The lab's own fixtures too, which may read more of the game (tests/unit/fixture-globals.txt): one that reads a
    // table it only makes further down fails as it loads, and every scenario with it.
    let fixture_allowed: std::collections::BTreeSet<String> = std::fs::read_to_string(root.join("tests/unit/fixture-globals.txt"))
        .context("read tests/unit/fixture-globals.txt")?
        .lines()
        .filter(|l| !l.starts_with('#'))
        .flat_map(|l| l.split_whitespace().map(str::to_string).collect::<Vec<_>>())
        .collect();
    let mut fixtures: Vec<std::path::PathBuf> = package::files(&root.join("tests/fixtures"))?
        .into_iter()
        .filter(|p| p.extension().is_some_and(|x| x == "lua"))
        .collect();
    fixtures.sort();
    let mut bad = Vec::new();
    for file in files.iter().chain(fixtures.iter()) {
        let fixture = fixtures.contains(file);
        let Ok(output) = std::process::Command::new("luajit").arg("-bl").arg(file).output() else {
            println!("SKIP globals (luajit is not installed)");
            return Ok(());
        };
        if !output.status.success() {
            bail!("{} does not compile: {}", file.display(), String::from_utf8_lossy(&output.stderr).trim());
        }
        for line in String::from_utf8_lossy(&output.stdout).lines().filter(|l| l.contains("GGET")) {
            if let Some(name) = line.rsplit('"').nth(1) {
                if !allowed.contains(name) && !(fixture && fixture_allowed.contains(name)) {
                    bad.push(format!("{} reads the global `{name}`", file.file_name().unwrap_or_default().to_string_lossy()));
                }
            }
        }
    }
    bad.sort();
    bad.dedup();
    if !bad.is_empty() {
        bail!("globals no one defines (tests/unit/globals.txt lists those that are): {}", bad.join("; "));
    }
    println!("PASS globals ({} files, {} fixtures)", files.len(), fixtures.len());
    Ok(())
}

pub fn run(game_dir: &Path, filter: Option<&str>) -> Result<()> {
    if filter.is_none() {
        globals()?;
    }
    let root = package::repo_root();
    let classpath = runner(game_dir)?;
    let modules = package::mod_source().join("common/media/lua/client");
    let tests = root.join("tests/unit");
    let mut names: Vec<String> = std::fs::read_dir(&tests)?
        .filter_map(|e| e.ok())
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.starts_with("test_") && n.ends_with(".lua"))
        .filter(|n| filter.is_none_or(|f| n.contains(f)))
        .collect();
    names.sort();
    if names.is_empty() {
        bail!("no unit tests matched");
    }
    let mut failed = Vec::new();
    for name in &names {
        let output = game::tool_java(game_dir)
            .arg("-cp")
            .arg(&classpath)
            .arg("KahluaRunner")
            .arg(&modules)
            .arg(&tests)
            .arg(name)
            .output()?;
        let text = String::from_utf8_lossy(&output.stdout);
        let err = String::from_utf8_lossy(&output.stderr);
        if output.status.success() && text.contains(&format!("KAHLUA PASS {name}")) {
            let cases = text.lines().filter(|l| l.starts_with("ok ")).count();
            println!("PASS {name} ({cases} cases)");
        } else {
            println!("FAIL {name}\n{text}{err}");
            failed.push(name.clone());
        }
    }
    if !failed.is_empty() {
        bail!("{} unit file(s) failed: {}", failed.len(), failed.join(", "));
    }
    Ok(())
}

#[cfg(test)]
mod parts_tests {
    use super::Parts;

    #[test]
    fn two_workers_shares_add_up_to_the_scoreboard() {
        // Two workers' shares of a 540-round arena, as run.lua prints them.
        let mut p = Parts::default();
        p.add("survived=250 total=270 bites=150 bitten=24 kills=300 spawned=2300 ratchet=true");
        p.add("survived=237 total=270 bites=151 bitten=24 kills=329 spawned=2350 ratchet=true");
        assert_eq!((p.workers, p.survived, p.total), (2, 487, 540));
        assert_eq!((p.bites, p.bitten, p.kills, p.spawned), (301, 48, 629, 4650));
        assert!(p.ratchet);
    }
}
