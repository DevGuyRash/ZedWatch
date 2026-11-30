//! `zw-lab tune`: search ZedWatch's own decision constants for values that survive more arena
//! rounds. Only what `tests/arena/tunable.lua` lists can move: the planner's weights, when close
//! combat starts, the reflex's distances, the fight verdict's margins. Never the game's facts
//! (Rules, GameFacts, Measured, the arena's weapons, Model's measured priors): tuning those
//! would make the model wrong in order to win in it.
//!
//! A candidate is the current values with one constant moved a step (a weight times or over
//! 1.3, anything else its step either way). Every candidate plays the training rounds, rounds
//! past the ten the arena's record holds, several at once in parallel processes at the lowest
//! CPU priority (fights are seeded and hermetic, so a candidate scores the same wherever it
//! runs). The move that survives the most, if it beats the incumbent by at least `margin`
//! rounds, is kept and the next pass starts from it. The values found are then played against
//! the starting ones on rounds neither saw: the recorded ten, a further block, and every
//! hunted arrangement not yet survived. Nothing in the source changes: the report lists each
//! change with its numbers, to review, apply, re-baseline and confirm in the game lab.

use crate::{game, kahlua, package};
use anyhow::{Context, Result, bail};
use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::path::Path;
use std::sync::Mutex;

/// One constant the search may move.
#[derive(Clone, Debug)]
struct Tunable {
    path: String,
    value: f64,
    min: f64,
    max: f64,
    /// `None`: a weight, moved by a factor; `Some(step)`: moved by adding it.
    step: Option<f64>,
}

/// What a run of the arena scored.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Score {
    survived: i64,
    rounds: i64,
    bites: i64,
    kills: i64,
}

impl Score {
    /// Survival first; then fewer bites, then more kills.
    fn key(&self) -> (i64, i64, i64) {
        (self.survived, -self.bites, self.kills)
    }
}

/// Scores already played, kept in the evidence directory's `scores.tsv` as each finishes, so
/// an interrupted search resumes where it stopped (`--resume`).
struct Cache {
    path: std::path::PathBuf,
    scores: Mutex<BTreeMap<String, Score>>,
}

impl Cache {
    fn open(evidence: &Path) -> Result<Cache> {
        let path = evidence.join("scores.tsv");
        let mut scores = BTreeMap::new();
        for line in std::fs::read_to_string(&path).unwrap_or_default().lines() {
            let f: Vec<&str> = line.split('\t').collect();
            // Older rows have no interpreter and may contain partial runs.
            let [_, _, _, _, _, survived, rounds, bites, kills] = f.as_slice() else { continue };
            let (Ok(survived), Ok(rounds), Ok(bites), Ok(kills)) = (survived.parse(), rounds.parse(), bites.parse(), kills.parse()) else { continue };
            if rounds > 0 && (0..=rounds).contains(&survived) && bites >= 0 && kills >= 0 {
                scores.insert(f[..5].join("\t"), Score { survived, rounds, bites, kills });
            }
        }
        Ok(Cache { path, scores: Mutex::new(scores) })
    }

    fn get(&self, key: &str) -> Option<Score> {
        self.scores.lock().unwrap().get(key).copied()
    }

    fn put(&self, key: String, s: Score) -> Result<()> {
        use std::io::Write as _;
        let mut scores = self.scores.lock().unwrap();
        let mut file = std::fs::OpenOptions::new().create(true).append(true).open(&self.path)?;
        writeln!(file, "{key}\t{}\t{}\t{}\t{}", s.survived, s.rounds, s.bites, s.kills)?;
        scores.insert(key, s);
        Ok(())
    }
}

/// Values as the arena takes them: "path=value;...".
fn spec(values: &BTreeMap<String, f64>) -> String {
    values.iter().map(|(p, v)| format!("{p}={v}")).collect::<Vec<_>>().join(";")
}

fn round4(v: f64) -> f64 {
    if v == 0.0 {
        return 0.0;
    }
    let digits = 4 - v.abs().log10().floor() as i32 - 1;
    let f = 10f64.powi(digits);
    (v * f).round() / f
}

/// Whether the search plays its rounds under LuaJIT (Options.fast): some ten times as many in the same time.
static FAST: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Run the arena's run.lua with `args` (after the script name) and return its output.
fn arena(game_dir: &Path, classpath: &str, args: &[String]) -> Result<String> {
    if FAST.load(std::sync::atomic::Ordering::Relaxed) {
        let output = kahlua::arena_fast(args)?;
        let text = String::from_utf8_lossy(&output.stdout).into_owned();
        if !text.contains("ARENA ") && !text.contains("TUNABLE ") {
            bail!("the arena did not run: {}", String::from_utf8_lossy(&output.stderr).lines().next().unwrap_or(""));
        }
        return Ok(text);
    }
    let root = package::repo_root();
    let output = game::tool_java(game_dir)
        .arg("-cp")
        .arg(classpath)
        .arg("KahluaRunner")
        .arg(package::mod_source().join("common/media/lua/client"))
        .arg(root.join("tests/arena"))
        .arg("run.lua")
        .args(args)
        .output()?;
    let text = String::from_utf8_lossy(&output.stdout).into_owned();
    if !text.contains("ARENA ") && !text.contains("TUNABLE ") {
        bail!("the arena did not run: {}", String::from_utf8_lossy(&output.stderr).lines().find(|l| l.contains("Exception")).unwrap_or(""));
    }
    Ok(text)
}

/// Read the completed arena scoreboard. A lost round gives the runner a failing exit status
/// even when it finished, while an interrupted run can already have printed scenario scores.
fn score(text: &str) -> Result<Score> {
    let mut lines = text.lines();
    let totals = lines.find_map(|line| line.strip_prefix("ARENA score: ")).context("arena stopped before its scoreboard")?;
    let fields: Vec<_> = totals.split_whitespace().collect();
    let [bites, "bites", "in", _, "of", rounds, "rounds,", kills, "of", _, "zombies", "killed", ..] = fields.as_slice() else {
        bail!("unreadable arena scoreboard: {totals}");
    };
    let survival = lines.next().and_then(|line| line.strip_prefix("ARENA ")?.strip_suffix(" survived")).context("missing arena survival total")?;
    let (won, of) = survival.split_once('/').context("unreadable arena survival total")?;
    let s = Score { survived: won.parse()?, rounds: rounds.parse()?, bites: bites.parse()?, kills: kills.parse()? };
    if s.rounds == 0 || of.parse::<i64>()? != s.rounds || !(0..=s.rounds).contains(&s.survived) {
        bail!("inconsistent arena round totals: {survival}, scoreboard has {} rounds", s.rounds);
    }
    Ok(s)
}

/// Play `rounds` rounds from `first` of every scenario (or those matching `filter`) with
/// `values`, or take the score from the cache when it was played before.
fn evaluate(game_dir: &Path, classpath: &str, cache: &Cache, values: &BTreeMap<String, f64>, filter: &str, first: u32, rounds: u32) -> Result<Score> {
    let runner = if FAST.load(std::sync::atomic::Ordering::Relaxed) { "luajit" } else { "kahlua" };
    let key = format!("{runner}\t{filter}\t{first}\t{rounds}\t{}", spec(values));
    if let Some(s) = cache.get(&key) {
        return Ok(s);
    }
    let args = [filter.to_string(), String::new(), rounds.to_string(), first.to_string(), String::new(), "0".to_string(), spec(values)];
    let s = score(&arena(game_dir, classpath, &args)?)?;
    cache.put(key, s)?;
    Ok(s)
}

/// Evaluate every candidate, `workers` at a time.
fn evaluate_all(game_dir: &Path, classpath: &str, cache: &Cache, candidates: &[BTreeMap<String, f64>], first: u32, rounds: u32, workers: usize) -> Result<Vec<Score>> {
    let results: Mutex<Vec<Option<Result<Score>>>> = Mutex::new((0..candidates.len()).map(|_| None).collect());
    let next = Mutex::new(0usize);
    std::thread::scope(|scope| {
        for _ in 0..workers.max(1).min(candidates.len().max(1)) {
            scope.spawn(|| {
                loop {
                    let i = {
                        let mut n = next.lock().unwrap();
                        let i = *n;
                        *n += 1;
                        i
                    };
                    if i >= candidates.len() {
                        break;
                    }
                    let r = evaluate(game_dir, classpath, cache, &candidates[i], "", first, rounds);
                    results.lock().unwrap()[i] = Some(r);
                }
            });
        }
    });
    results.into_inner().unwrap().into_iter().map(|r| r.unwrap_or_else(|| bail!("candidate not run"))).collect()
}

/// The tunable constants with their current values (run.lua's "tunables" mode).
fn tunables(game_dir: &Path, classpath: &str) -> Result<Vec<Tunable>> {
    let text = arena(game_dir, classpath, &[String::new(), "tunables".to_string()])?;
    let mut out = Vec::new();
    for line in text.lines() {
        let f: Vec<&str> = line.split_whitespace().collect();
        if f.len() == 6 && f[0] == "TUNABLE" {
            let num = |s: &str| s.parse::<f64>().with_context(|| format!("unreadable tunable line: {line}"));
            out.push(Tunable {
                path: f[1].to_string(),
                value: num(f[2])?,
                min: num(f[3])?,
                max: num(f[4])?,
                step: if f[5] == "scale" { None } else { Some(num(f[5])?) },
            });
        }
    }
    if out.is_empty() {
        bail!("the arena listed no tunable constants");
    }
    Ok(out)
}

/// One step either way for every tunable, from `values`.
fn moves(tunables: &[Tunable], values: &BTreeMap<String, f64>) -> Vec<(String, f64)> {
    let mut out = Vec::new();
    for t in tunables {
        let v = values.get(&t.path).copied().unwrap_or(t.value);
        let tries = match t.step {
            None => [v * 1.3, v / 1.3],
            Some(s) => [v + s, v - s],
        };
        for n in tries {
            let n = round4(n.clamp(t.min, t.max));
            if (n - v).abs() > 1e-9 && !out.iter().any(|(p, x): &(String, f64)| *p == t.path && (*x - n).abs() < 1e-9) {
                out.push((t.path.clone(), n));
            }
        }
    }
    out
}

/// Lower this process's CPU priority, and with it every arena process it starts.
fn lowest_priority() {
    unsafe extern "C" {
        fn setpriority(which: i32, who: u32, prio: i32) -> i32;
    }
    // PRIO_PROCESS = 0, this process = 0.
    unsafe {
        setpriority(0, 0, 19);
    }
}

pub struct Options {
    pub train_first: u32,
    pub train_rounds: u32,
    pub valid_first: u32,
    pub valid_rounds: u32,
    pub passes: u32,
    pub workers: usize,
    pub margin: i64,
    /// Continue a search in an existing evidence directory, reusing its saved scores.
    pub resume: bool,
    /// Play the rounds under LuaJIT.
    pub fast: bool,
    /// Write what was found into Tuned.lua, if it holds on the rounds the search never played.
    pub write: bool,
}

/// The mod's generated file of searched values, and what it holds now.
fn tuned_path() -> std::path::PathBuf {
    package::mod_source().join("common/media/lua/client/ZedWatch/Tuned.lua")
}

fn tuned_now() -> BTreeMap<String, f64> {
    let mut out = BTreeMap::new();
    for line in std::fs::read_to_string(tuned_path()).unwrap_or_default().lines() {
        let Some(rest) = line.trim().strip_prefix("[\"") else { continue };
        if let Some((path, value)) = rest.split_once("\"] = ") {
            if let Ok(v) = value.trim_end_matches(',').parse::<f64>() {
                out.insert(path.to_string(), v);
            }
        }
    }
    out
}

fn write_tuned(values: &BTreeMap<String, f64>) -> Result<()> {
    let mut all = tuned_now();
    for (p, v) in values {
        all.insert(p.clone(), *v);
    }
    let mut text = String::from(
        "-- Generated by `zw-lab tune --write`: do not edit. ZedWatch's own weights and distances as the search found\n\
         -- them over arena rounds, kept only where they held on rounds the search never played. Brain sets them over\n\
         -- the values it starts from.\n\
         return {\n",
    );
    for (p, v) in &all {
        text.push_str(&format!("    [\"{p}\"] = {v},\n"));
    }
    text.push_str("}\n");
    std::fs::write(tuned_path(), text)?;
    Ok(())
}

pub fn run(game_dir: &Path, evidence: &Path, o: &Options) -> Result<()> {
    if evidence.exists() && !o.resume {
        bail!("evidence directory already exists: {} (--resume continues it)", evidence.display());
    }
    std::fs::create_dir_all(evidence)?;
    lowest_priority();
    let cache = Cache::open(evidence)?;
    FAST.store(o.fast, std::sync::atomic::Ordering::Relaxed);
    let classpath = if o.fast { String::new() } else { kahlua::classpath(game_dir)? };
    let list = tunables(game_dir, &classpath)?;
    let start: BTreeMap<String, f64> = BTreeMap::new();
    let mut values = start.clone();
    let mut report = String::new();
    writeln!(report, "# zw-lab tune\n")?;
    writeln!(
        report,
        "Training on rounds {}-{} of every arena scenario; candidates are kept only if they survive at least {} more rounds. The values found are checked against the starting ones on the recorded rounds 0-9, rounds {}-{} and every hunted arrangement not yet survived.\n",
        o.train_first,
        o.train_first + o.train_rounds - 1,
        o.margin,
        o.valid_first,
        o.valid_first + o.valid_rounds - 1
    )?;
    let mut best = evaluate(game_dir, &classpath, &cache, &values, "", o.train_first, o.train_rounds)?;
    println!("TUNE start: {}/{} survived, bites {}, kills {}", best.survived, best.rounds, best.bites, best.kills);
    writeln!(report, "Start: {} of {} survived, {} bites, {} kills.\n", best.survived, best.rounds, best.bites, best.kills)?;
    for pass in 1..=o.passes {
        let tries = moves(&list, &values);
        let candidates: Vec<BTreeMap<String, f64>> = tries
            .iter()
            .map(|(p, v)| {
                let mut c = values.clone();
                c.insert(p.clone(), *v);
                c
            })
            .collect();
        let scores = evaluate_all(game_dir, &classpath, &cache, &candidates, o.train_first, o.train_rounds, o.workers)?;
        writeln!(report, "## Pass {pass}\n\n| Change | Survived | Bites | Kills |\n|---|---|---|---|")?;
        let mut order: Vec<usize> = (0..tries.len()).collect();
        order.sort_by(|a, b| scores[*b].key().cmp(&scores[*a].key()));
        for &i in &order {
            let (p, v) = &tries[i];
            let was = values.get(p).copied().or_else(|| list.iter().find(|t| &t.path == p).map(|t| t.value)).unwrap_or(0.0);
            writeln!(report, "| `{p}` {was} → {v} | {} | {} | {} |", scores[i].survived, scores[i].bites, scores[i].kills)?;
        }
        let top = order[0];
        println!(
            "TUNE pass {pass}: best {} = {} survives {} (incumbent {})",
            tries[top].0, tries[top].1, scores[top].survived, best.survived
        );
        let stop = scores[top].survived < best.survived + o.margin;
        if !stop {
            values = candidates[top].clone();
            best = scores[top];
            writeln!(report, "\nKept `{}` = {}: {} of {} survived.\n", tries[top].0, tries[top].1, best.survived, best.rounds)?;
        } else {
            writeln!(report, "\nNo change survives {} more rounds than the incumbent ({}): the search stops.\n", o.margin, best.survived)?;
        }
        std::fs::write(evidence.join("report.md"), &report)?;
        if stop {
            break;
        }
    }
    // Unseen rounds: the record, a further block, the open hunted arrangements.
    writeln!(report, "## Checked on rounds the search never played\n")?;
    let hunted = std::fs::read_to_string(package::repo_root().join("tests/arena/hunted.lua")).unwrap_or_default();
    let open: Vec<(String, u32)> = hunted
        .lines()
        .filter(|l| l.contains("survived = false"))
        .filter_map(|l| {
            let sc = l.split("scenario = \"").nth(1)?.split('"').next()?.to_string();
            let round = l.split("round = ").nth(1)?.split(',').next()?.trim().parse().ok()?;
            Some((sc, round))
        })
        .collect();
    writeln!(report, "| Rounds | Start | Found |\n|---|---|---|")?;
    let mut lines = Vec::new();
    for (label, first, rounds) in [("recorded 0-9", 0u32, 10u32), ("further block", o.valid_first, o.valid_rounds)] {
        let both = evaluate_all(game_dir, &classpath, &cache, &[start.clone(), values.clone()], first, rounds, 2)?;
        lines.push((label.to_string(), both[0], both[1]));
    }
    let (mut hs, mut hv) = (Score::default(), Score::default());
    for (sc, round) in &open {
        let a = evaluate(game_dir, &classpath, &cache, &start, sc, *round, 1)?;
        let b = evaluate(game_dir, &classpath, &cache, &values, sc, *round, 1)?;
        for (acc, s) in [(&mut hs, a), (&mut hv, b)] {
            acc.survived += s.survived;
            acc.rounds += s.rounds;
            acc.bites += s.bites;
            acc.kills += s.kills;
        }
    }
    lines.push((format!("hunted, open ({})", open.len()), hs, hv));
    for (label, a, b) in &lines {
        writeln!(report, "| {label} | {} of {} ({} bites) | {} of {} ({} bites) |", a.survived, a.rounds, a.bites, b.survived, b.rounds, b.bites)?;
        println!("TUNE check {label}: start {}/{} found {}/{}", a.survived, a.rounds, b.survived, b.rounds);
    }
    writeln!(report, "\n## Values found\n")?;
    if values.is_empty() {
        writeln!(report, "None: the starting values stand.")?;
    }
    for (p, v) in &values {
        let was = list.iter().find(|t| &t.path == p).map(|t| t.value).unwrap_or(0.0);
        writeln!(report, "- `{p}`: {was} → {v}")?;
    }
    // Kept only where it holds on what the search never played: as many rounds survived and no more bites, in every block.
    let holds = lines.iter().all(|(_, a, b)| b.survived >= a.survived && b.bites <= a.bites);
    if o.write && !values.is_empty() && holds {
        write_tuned(&values)?;
        writeln!(report, "\nWritten to Tuned.lua.")?;
        println!("TUNE wrote {} value(s) to Tuned.lua", values.len());
    } else if o.write {
        writeln!(report, "\nNothing written: {}.", if values.is_empty() { "nothing was found" } else { "what was found does not hold on unseen rounds" })?;
        println!("TUNE wrote nothing");
    }
    std::fs::write(evidence.join("report.md"), &report)?;
    println!("TUNE report: {}", evidence.join("report.md").display());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_weight_moves_by_a_factor_and_a_distance_by_its_step_within_range() {
        let list = vec![
            Tunable { path: "Brain.WEIGHTS.fight.kill".into(), value: 15.0, min: 1.0, max: 200.0, step: None },
            Tunable { path: "Brain.REFLEX_SHOVE".into(), value: 0.85, min: 0.5, max: 0.85, step: Some(0.05) },
        ];
        // 15 x 1.3 = 19.5 and 15 / 1.3 = 11.54 (four figures); 0.85 + 0.05 is out of range, so
        // only 0.8.
        let m = moves(&list, &BTreeMap::new());
        assert_eq!(m, vec![("Brain.WEIGHTS.fight.kill".to_string(), 19.5), ("Brain.WEIGHTS.fight.kill".to_string(), 11.54), ("Brain.REFLEX_SHOVE".to_string(), 0.8)]);
    }

    #[test]
    fn saved_scores_are_read_back_when_a_search_resumes() {
        let dir = std::env::temp_dir().join(format!("zw-tune-cache-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let s = Score { survived: 255, rounds: 260, bites: 31, kills: 140 };
        Cache::open(&dir).unwrap().put("luajit\t\t10\t20\tBrain.CLOSE=5".to_string(), s).unwrap();
        assert_eq!(Cache::open(&dir).unwrap().get("luajit\t\t10\t20\tBrain.CLOSE=5"), Some(s));
        assert_eq!(Cache::open(&dir).unwrap().get("kahlua\t\t10\t20\tBrain.CLOSE=5"), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn tuning_requires_the_completed_scoreboard() {
        let partial = "ARENA a doom 9/10 survived bites=15 kills=10/20 falls=0";
        assert!(score(partial).is_err());

        let totals = "ARENA score: 15 bites in 1 of 20 rounds, 20 of 30 zombies killed (67%)";
        assert!(score(totals).is_err());
        assert!(score(&format!("{totals}\nARENA 9/10 survived")).is_err());
        let out = format!("{partial}\n{totals}\nARENA 19/20 survived\n");
        assert_eq!(score(&out).unwrap(), Score { survived: 19, rounds: 20, bites: 15, kills: 20 });
    }
}
