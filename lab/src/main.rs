//! `zw-lab`: build, test, and exercise ZedWatch against a real headless multiplayer game.

mod calibrate;
mod facts;
mod game;
mod kahlua;
mod package;
mod replay;
mod scenario;
mod session;
mod tune;

use anyhow::{Context, Result, bail};
use clap::{Parser, Subcommand, ValueEnum};
use std::path::PathBuf;
use std::time::{Duration, Instant};

#[derive(Parser)]
#[command(name = "zw-lab", about = "ZedWatch build and headless multiplayer lab")]
struct Cli {
    /// Folder containing projectzomboid.jar (defaults to $PZ_GAME_DIR or the Steam library).
    #[arg(long, global = true)]
    game: Option<PathBuf>,
    #[command(subcommand)]
    command: Cmd,
}

#[derive(Subcommand)]
enum Cmd {
    /// Build the Workshop-layout package (Contents/mods/ZedWatch).
    Build {
        #[arg(long, default_value = "dist/ZedWatch")]
        out: PathBuf,
    },
    /// Run the pure-logic Lua unit tests inside the game's Kahlua interpreter.
    Unit {
        /// Only run test files whose name contains this text.
        filter: Option<String>,
    },
    /// Run the arena: whole fights in the hermetic combat world under the doom rules, with
    /// ZedWatch's decision code in the loop (inside the game's Kahlua interpreter).
    Arena {
        /// Only run scenarios whose name contains this text.
        filter: Option<String>,
        /// Print every decision and bite.
        #[arg(long)]
        trace: bool,
        /// Also print every step with a zombie within two tiles.
        #[arg(long)]
        steps: bool,
        /// Print every decision with its leading candidates and what their scores are made of.
        #[arg(long)]
        explain: bool,
        /// Run each scenario this many times: reseeded, the scene turned and the zombies moved
        /// a little after the first round. Ten rounds from round 0 compare against the
        /// recorded baseline (tests/arena/baseline.lua).
        #[arg(long, default_value_t = 10)]
        rounds: u32,
        /// Start from this round (to replay one round: `--round K` alone).
        #[arg(long, default_value_t = 0)]
        round: u32,
        /// Fight every armed scenario with this game weapon (its script name, e.g. Katana).
        #[arg(long)]
        weapon: Option<String>,
        /// Sweep every class of game weapon through the weapon checks (the filter, if any,
        /// picks weapon types; --rounds sets rounds per check, default 2).
        #[arg(long)]
        weapons: bool,
        /// Run under LuaJIT instead of the game's interpreter: some ten times as fast, and run for run alike, for working
        /// turns (the game's interpreter confirms before a record changes).
        #[arg(long)]
        fast: bool,
        /// Hunt for losing arrangements: play this many rounds past the recorded ones for
        /// every doomsday scenario and keep each one lost in tests/arena/hunted.lua.
        #[arg(long, default_value_t = 0)]
        hunt: u32,
    },
    /// Read the facts the decision code takes from the game (melee animation timings per
    /// weapon type, every melee weapon's script values) into GameFacts.lua and the arena's
    /// weapons.lua; with --check, fail when the committed files no longer match the game.
    Facts {
        #[arg(long)]
        check: bool,
        /// Accept changed fingerprints of the engine code Rules values were read from, once
        /// that code has been re-read and Rules brought up to date.
        #[arg(long)]
        accept_engine: bool,
    },
    /// Replay a game run's own moments in the arena (the snapshots the lab's client writes while ZedWatch has
    /// control) and set what came of each in the game beside what came of it in the arena: where the game took a
    /// hit the arena did not foresee, the model is kinder than the game.
    Replay {
        /// The run's evidence directory (with its client log, and the run's own output as run.txt).
        #[arg(long)]
        evidence: PathBuf,
        /// Rounds each snapshot is played under the usual case.
        #[arg(long, default_value_t = 6)]
        rounds: u32,
    },
    /// Conformance: is the model right about a run it was not made from? Holds a run out (the newest under .lab/ by
    /// default), measures the model's ranges from all the others and says, kind by kind, whether the run's own
    /// readings stayed inside them.
    Conform {
        /// The runs to hold out (default: the newest under .lab/).
        #[arg(long)]
        evidence: Vec<PathBuf>,
        /// Hold out every run in turn.
        #[arg(long)]
        all: bool,
    },
    /// After a game update, or with new traces: everything the mod knows of the game brought up to date and proved
    /// again, in one go. Reads the game's facts anew (as `facts`), measures anew from the lab's traces (as
    /// `calibrate`), then runs the unit tests and the arena on the result. Nothing is typed by hand; where the
    /// engine's own code has changed, `facts` stops and names what to re-read.
    Refresh,
    /// Measure what no game file holds (how long zombies reel from blows and shoves, how long
    /// a bite leaves the survivor reeling) from the lab's combat traces into Measured.lua; with
    /// --check, fail when the committed file no longer matches the traces at hand.
    Calibrate {
        /// Evidence directories to read (default: every one under .lab/ with a client log).
        #[arg(long)]
        evidence: Vec<PathBuf>,
        #[arg(long)]
        check: bool,
    },
    /// Search ZedWatch's own decision constants (tests/arena/tunable.lua; never the game's
    /// facts) for values that survive more arena rounds, and check them on rounds the search
    /// never played. Writes a report to review; changes no source.
    Tune {
        #[arg(long)]
        evidence: PathBuf,
        /// Training rounds: this many from --train-first (past the recorded ten by default).
        #[arg(long, default_value_t = 20)]
        train_rounds: u32,
        #[arg(long, default_value_t = 10)]
        train_first: u32,
        /// The further block of unseen rounds the result is checked on.
        #[arg(long, default_value_t = 30)]
        valid_rounds: u32,
        #[arg(long, default_value_t = 40)]
        valid_first: u32,
        /// Passes of one-step moves; each keeps the best move if it earns its margin.
        #[arg(long, default_value_t = 3)]
        passes: u32,
        /// Arena processes at once (each kept to the lab's two cores at the lowest CPU priority).
        #[arg(long, default_value_t = 1)]
        workers: usize,
        /// Rounds a move must survive beyond the incumbent's to be kept.
        #[arg(long, default_value_t = 3)]
        margin: i64,
        /// Continue an interrupted search in its evidence directory, reusing its saved scores.
        #[arg(long)]
        resume: bool,
        /// Play the rounds under LuaJIT: some ten times as many in the same time.
        #[arg(long)]
        fast: bool,
        /// Write what was found into Tuned.lua (generated), if it holds on the rounds the search never played.
        #[arg(long)]
        write: bool,
    },
    /// Start a disposable server + headless client session and keep it running.
    Session {
        #[arg(long)]
        evidence: PathBuf,
    },
    /// Send one fixture command to a running session and print its acknowledgement.
    Send {
        #[arg(long)]
        evidence: PathBuf,
        side: Side,
        line: String,
    },
    /// Stop a session recorded in <evidence>/session.json.
    Stop {
        #[arg(long)]
        evidence: PathBuf,
    },
    /// Run scenario rounds against a fresh session and write report.json / report.md.
    Scenario {
        #[arg(long)]
        evidence: PathBuf,
        /// Only scenarios whose name contains one of these filters.
        #[arg(long)]
        only: Vec<String>,
        /// Repeat every scenario this many times with different seeds.
        #[arg(long, default_value_t = 1)]
        rounds: u32,
        /// List scenarios without running them.
        #[arg(long)]
        list: bool,
        /// First round number (layouts rotate per round; 1 is the canonical layout).
        #[arg(long, default_value_t = 1)]
        start_round: u32,
    },
}

#[derive(Clone, Copy, ValueEnum)]
enum Side {
    Client,
    Server,
}

fn fixtures() -> Vec<PathBuf> {
    let root = package::repo_root().join("tests/fixtures");
    vec![root.join(session::CLIENT_FIXTURE), root.join(session::SERVER_FIXTURE)]
}

fn send(evidence: &std::path::Path, side: Side, line: &str) -> Result<String> {
    let (file, log, prefix) = match side {
        Side::Client => (evidence.join("client-cache/Lua/zwlab-client-cmd.txt"), evidence.join("client-cache/console.txt"), "[ZWLAB] ACK"),
        Side::Server => (evidence.join("server-cache/Lua/zwlab-server-cmd.txt"), evidence.join("server-cache/server-console.txt"), "[ZWLAB-S] ACK"),
    };
    let start = std::fs::metadata(&log).map(|m| m.len()).unwrap_or(0);
    let seq = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_millis() as u64;
    session::Session::write_command(&file, seq, line)?;
    let marker = format!("{prefix} {seq} ");
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        let text = std::fs::read(&log).context("read session log")?;
        let tail = String::from_utf8_lossy(&text[start.min(text.len() as u64) as usize..]).into_owned();
        if let Some(line) = tail.lines().find(|l| l.contains(&marker)) {
            return Ok(line.to_string());
        }
        if Instant::now() > deadline {
            bail!("no acknowledgement for `{line}`");
        }
        std::thread::sleep(Duration::from_millis(150));
    }
}

fn main() -> Result<()> {
    let cli = Cli::parse();
    match cli.command {
        Cmd::Build { out } => {
            let root = package::build(&out)?;
            println!("built {}", root.display());
        }
        Cmd::Unit { filter } => kahlua::run(&game::game_dir(cli.game.as_deref())?, filter.as_deref())?,
        Cmd::Arena { filter, trace, steps, explain, rounds, round, weapon, weapons, hunt, fast } => {
            let mode = if explain { "explain" } else if steps { "steps" } else if trace { "trace" } else { "" };
            let weapon = if weapons { "classes".to_string() } else { weapon.unwrap_or_default() };
            let rounds = if weapons && rounds == 10 { 2 } else { rounds.max(1) };
            kahlua::arena(&game::game_dir(cli.game.as_deref())?, filter.as_deref(), mode, rounds, round, &weapon, hunt, fast)?
        }
        Cmd::Facts { check, accept_engine } => facts::run(&game::game_dir(cli.game.as_deref())?, check, accept_engine)?,
        Cmd::Calibrate { evidence, check } => calibrate::run(&evidence, check)?,
        Cmd::Conform { evidence, all } => calibrate::conform(&evidence, all)?,
        Cmd::Replay { evidence, rounds } => replay::run(&evidence, rounds)?,
        Cmd::Refresh => {
            let game = game::game_dir(cli.game.as_deref())?;
            println!("REFRESH 1/4 the game's facts");
            facts::run(&game, false, false)?;
            println!("REFRESH 2/4 what play has shown");
            calibrate::run(&[], false)?;
            println!("REFRESH 3/4 the unit tests");
            kahlua::run(&game, None)?;
            println!("REFRESH 4/4 the arena");
            kahlua::arena(&game, None, "", 10, 0, "", 0, false)?;
            println!("REFRESH done: review the diff of GameFacts.lua, Measured.lua and tests/arena/weapons.lua");
        }
        Cmd::Tune { evidence, train_rounds, train_first, valid_rounds, valid_first, passes, workers, margin, resume, fast, write } => tune::run(
            &game::game_dir(cli.game.as_deref())?,
            &evidence,
            &tune::Options { train_first, train_rounds, valid_first, valid_rounds, passes, workers, margin, resume, fast, write },
        )?,
        Cmd::Session { evidence } => {
            let mut session = session::Session::start(&game::game_dir(cli.game.as_deref())?, &evidence, &fixtures())?;
            let ready = session.wait_ready(Duration::from_secs(900))?;
            println!("{ready}");
            session.wait_forever()?;
        }
        Cmd::Send { evidence, side, line } => println!("{}", send(&evidence, side, &line)?),
        Cmd::Stop { evidence } => session::stop_recorded(&evidence)?,
        Cmd::Scenario { evidence, only, rounds, list, start_round } => {
            let catalog = scenario::catalog();
            let chosen: Vec<_> = catalog
                .into_iter()
                .filter(|s| only.is_empty() || only.iter().any(|f| s.name.contains(f.as_str())))
                .collect();
            if list {
                for s in &chosen {
                    println!("{:<34} {}", s.name, s.summary);
                }
                return Ok(());
            }
            if chosen.is_empty() {
                bail!("no scenarios matched");
            }
            let game_dir = game::game_dir(cli.game.as_deref())?;
            scenario::run(&game_dir, &evidence, &fixtures(), &chosen, rounds, start_round)?;
        }
    }
    Ok(())
}
