//! Measured facts about the engine, from the lab's combat traces (`zw-lab scenario` runs).
//!
//! Some of the engine's timing is in no file: how long a zombie reels from a blow before it
//! comes on again, how long a shove staggers one, how long a bite or a crawler's attack leaves
//! the survivor reeling. The lab's trace stamps every state change of the survivor and of the
//! zombies near it; `zw-lab calibrate` reads every trace under `.lab/` and writes, for each
//! quantity, how often it was seen and its least, median and greatest value to `Measured.lua`,
//! which ships with the mod. A reading under half or over twice the median is another event
//! cutting in (a state change the trace missed, a zombie left standing), not the reaction, and
//! is set aside and counted. Rules takes the doom, normal and happy values from it: the worst
//! reading, the median and the best. Only runs written by the game build of the newest trace
//! count, so after a game update one scenario run and then `zw-lab calibrate` start the record
//! afresh from the updated game, and a run whose game ran under 15 frames a second (the machine
//! busy elsewhere) is left out, its timings being the machine's; `--check` fails when the file
//! no longer matches the traces at hand.

use anyhow::{Context, Result, bail};
use std::collections::{BTreeMap, HashMap};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

/// Zombie states that mean it is coming on again (a reaction that ends in any other state was
/// cut short: knocked down, hit again, killed).
const RECOVERED: &[&str] = &[
    "WalkTowardState",
    "LungeState",
    "LungeNetworkState",
    "ZombieIdleState",
    "AttackState",
    "PathFindState",
    "ZombieTurnAlerted",
    "ZombieFaceTargetState",
];

/// The measured quantities, in the order they are written, with what each is.
const QUANTITIES: &[(&str, &str)] = &[
    ("hitReaction", "s from a zombie's reaction to a blow until it comes on again"),
    ("shoveStagger", "s from a zombie's stagger from a shove until it comes on again (knock-downs excluded)"),
    ("recoil", "s the survivor reels after a bite or a crawler's attack"),
    ("bump", "s a bump halts the survivor when it does not end in a fall (until it moves or idles again)"),
    ("fall", "s from a bump that ends in a fall until the survivor has got up (moves or idles again)"),
];

/// Survivor states that mean it is on its feet and free again after a bump.
const ON_FEET: &[&str] = &["PlayerMovementState", "IdleState"];

/// One traced state change: when (ms), whose (`None`: the survivor), which state.
fn changes(text: &str) -> Vec<(u64, Option<String>, String)> {
    let mut out = Vec::new();
    for line in text.lines() {
        let Some(at) = line.find("[ZWLAB] ") else { continue };
        let fields: Vec<&str> = line[at + 8..].split(' ').collect();
        match fields.as_slice() {
            ["ZSTATE", t, id, state, ..] => {
                if let Ok(t) = t.parse() {
                    out.push((t, Some(id.to_string()), state.to_string()));
                }
            }
            ["PSTATE", t, state, ..] => {
                if let Ok(t) = t.parse() {
                    out.push((t, None, state.to_string()));
                }
            }
            _ => {}
        }
    }
    out
}

/// Add one trace's durations to `out`.
fn durations(text: &str, out: &mut BTreeMap<&'static str, Vec<f64>>) {
    let mut last: HashMap<Option<String>, (u64, String)> = HashMap::new();
    // A bump under way for the survivor: when it began, and whether it turned into a fall.
    let mut bump: Option<(u64, bool)> = None;
    for (t, who, state) in changes(text) {
        if who.is_none() {
            match state.as_str() {
                "BumpedState" => bump = bump.or(Some((t, false))),
                "PlayerGetUpState" => bump = bump.map(|(t0, _)| (t0, true)),
                s if ON_FEET.contains(&s) => {
                    if let Some((t0, fell)) = bump.take() {
                        let dt = t.saturating_sub(t0) as f64 / 1000.0;
                        if dt > 0.0 && dt < 30.0 {
                            out.entry(if fell { "fall" } else { "bump" }).or_default().push(dt);
                        }
                    }
                }
                _ => bump = None,
            }
        }
        if let Some((t0, s0)) = last.get(&who) {
            // A later session restarts the clock; anything longer than half a minute is not a
            // reaction but a state nobody left.
            let dt = t.saturating_sub(*t0) as f64 / 1000.0;
            if dt > 0.0 && dt < 30.0 {
                let quantity = match (&who, s0.as_str()) {
                    (Some(_), "ZombieHitReactionState") if RECOVERED.contains(&state.as_str()) => Some("hitReaction"),
                    (Some(_), "StaggerBackState") if RECOVERED.contains(&state.as_str()) => Some("shoveStagger"),
                    (None, "PlayerHitReactionState") if state != *s0 => Some("recoil"),
                    _ => None,
                };
                if let Some(q) = quantity {
                    out.entry(q).or_default().push(dt);
                }
            }
        }
        last.insert(who, (t, state));
    }
}

fn num(v: f64) -> String {
    let s = format!("{v:.3}");
    let s = s.trim_end_matches('0').trim_end_matches('.');
    if s.is_empty() { "0".to_string() } else { s.to_string() }
}

/// The nearest-rank percentile of sorted values.
fn percentile(sorted: &[f64], p: f64) -> f64 {
    sorted[((sorted.len() - 1) as f64 * p).round() as usize]
}

/// Sorted readings within half and twice their median, and how many fell outside.
fn cluster(sorted: &[f64]) -> (Vec<f64>, usize) {
    let median = percentile(sorted, 0.5);
    let kept: Vec<f64> = sorted.iter().copied().filter(|v| *v >= median / 2.0 && *v <= median * 2.0).collect();
    let aside = sorted.len() - kept.len();
    (kept, aside)
}

/// Below this client frame rate a run's timings are the machine's, not the engine's: a starved
/// game stretched a zombie's hit reaction to 6.8 s in run m7, at 5 frames a second.
const MIN_FPS: f64 = 15.0;

/// A run's median client frame rate while the trace is active: frames (the log's `f:`) over
/// the trace's own millisecond stamps, in 30 s windows.
fn fps(text: &str) -> Option<f64> {
    let mut pts: Vec<(u64, u64)> = Vec::new();
    for line in text.lines() {
        let Some(f) = line.find(" f:") else { continue };
        let Some(z) = line.find("[ZWLAB] ") else { continue };
        let frame = line[f + 3..].split(|c: char| !c.is_ascii_digit()).next().and_then(|v| v.parse().ok());
        let stamp = line[z + 8..].split_whitespace().nth(1).filter(|v| v.len() == 13).and_then(|v| v.parse().ok());
        if let (Some(frame), Some(stamp)) = (frame, stamp) {
            pts.push((frame, stamp));
        }
    }
    let mut rates = Vec::new();
    let mut i = 0;
    while i < pts.len() {
        let mut j = i;
        while j < pts.len() && pts[j].1.saturating_sub(pts[i].1) < 30_000 {
            j += 1;
        }
        if j < pts.len() && pts[j].1 > pts[i].1 && pts[j].0 >= pts[i].0 {
            rates.push((pts[j].0 - pts[i].0) as f64 / ((pts[j].1 - pts[i].1) as f64 / 1000.0));
        }
        i = j.max(i + 1);
    }
    if rates.is_empty() {
        return None;
    }
    rates.sort_by(f64::total_cmp);
    Some(rates[rates.len() / 2])
}

/// The game build a client log was written by (`version=42.22.2 3d39148846`), if it says.
fn build(text: &str) -> Option<String> {
    let at = text.find("version=42")?;
    let mut f = text[at + 8..].split_whitespace();
    Some(format!("{} {}", f.next()?, f.next()?))
}

/// `Measured.lua` from the client logs of the given evidence directories: only those written
/// by the game build of the newest one, so a run in an updated game starts the record afresh.
fn measured(dirs: &[PathBuf]) -> Result<String> {
    let mut logs = Vec::new();
    for dir in dirs {
        let path = dir.join("client.log");
        let Ok(bytes) = std::fs::read(&path) else { continue };
        let modified = std::fs::metadata(&path).and_then(|m| m.modified()).ok();
        let text = String::from_utf8_lossy(&bytes).into_owned();
        logs.push((modified, build(&text), dir.file_name().unwrap_or_default().to_string_lossy().into_owned(), text));
    }
    let Some(newest) = logs.iter().filter(|l| l.1.is_some()).max_by_key(|l| l.0).and_then(|l| l.1.clone()) else {
        bail!("no traced runs (client.log naming the game build) in the evidence directories");
    };
    let mut values: BTreeMap<&'static str, Vec<f64>> = BTreeMap::new();
    let (mut runs, mut starved) = (Vec::new(), Vec::new());
    for (_, b, name, text) in &logs {
        if b.as_deref() == Some(newest.as_str()) {
            // A run whose game was starved of the machine is left out (and named).
            if fps(text).is_some_and(|f| f < MIN_FPS) {
                starved.push(name.clone());
                continue;
            }
            durations(text, &mut values);
            runs.push(name.clone());
        }
    }
    runs.sort();
    starved.sort();
    let mut out = String::from(
        "-- Generated by `zw-lab calibrate` from the lab's combat traces: do not edit. For each\n\
         -- quantity measured in game: how many readings were kept (n) and set aside as another\n\
         -- event cutting in (under half or over twice the median), and the least, median and\n\
         -- greatest kept. Rules takes the doom, normal and happy values from them.\n\
         return {\n",
    );
    for (name, about) in QUANTITIES {
        let mut v = values.remove(name).unwrap_or_default();
        if v.is_empty() {
            continue;
        }
        v.sort_by(f64::total_cmp);
        let (kept, aside) = cluster(&v);
        writeln!(
            out,
            "    {name} = {{ n = {}, aside = {aside}, min = {}, median = {}, max = {} }}, -- {about}",
            kept.len(),
            num(kept[0]),
            num(percentile(&kept, 0.5)),
            num(kept[kept.len() - 1])
        )?;
    }
    writeln!(out, "    build = \"{newest}\",")?;
    writeln!(out, "    runs = {{ {} }},", runs.iter().map(|r| format!("\"{r}\"")).collect::<Vec<_>>().join(", "))?;
    // Runs left out because the game ran under MIN_FPS frames a second.
    writeln!(out, "    starved = {{ {} }},", starved.iter().map(|r| format!("\"{r}\"")).collect::<Vec<_>>().join(", "))?;
    out.push_str("}\n");
    Ok(out)
}

/// The evidence directories to read: those given, or every one under `.lab/`.
fn evidence(root: &Path, given: &[PathBuf]) -> Result<Vec<PathBuf>> {
    if !given.is_empty() {
        return Ok(given.to_vec());
    }
    let lab = root.join(".lab");
    let mut dirs: Vec<PathBuf> = std::fs::read_dir(&lab)
        .with_context(|| format!("read {}", lab.display()))?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.join("client.log").is_file())
        .collect();
    dirs.sort();
    Ok(dirs)
}

pub fn run(given: &[PathBuf], check: bool) -> Result<()> {
    let root = crate::package::repo_root();
    let path = root.join("mod/ZedWatch/common/media/lua/client/ZedWatch/Measured.lua");
    let text = measured(&evidence(&root, given)?)?;
    let current = std::fs::read_to_string(&path).unwrap_or_default();
    if check {
        if current != text {
            bail!("{} does not match the traces at hand: run `zw-lab calibrate`", path.display());
        }
        println!("measured facts match the traces");
    } else if current == text {
        println!("unchanged {}", path.display());
    } else {
        std::fs::write(&path, &text)?;
        println!("wrote {}", path.display());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reactions_that_end_in_recovery_are_measured_and_cut_ones_are_not() {
        // Zombie 7 reels 1.8 s from a blow and lunges again; zombie 8 reels 0.4 s and is
        // knocked down (cut short); a shove staggers zombie 7 for 0.69 s; the survivor reels
        // 1.5 s from a bite.
        let trace = "\
LOG  : Lua f:1> [ZWLAB] ZSTATE 1000 7 ZombieHitReactionState - d=0.9 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:2> [ZWLAB] ZSTATE 1100 8 ZombieHitReactionState - d=1.0 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:3> [ZWLAB] ZSTATE 1500 8 ZombieOnGroundState - d=1.2 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:4> [ZWLAB] ZSTATE 2800 7 LungeState - d=0.9 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:5> [ZWLAB] PSTATE 3000 PlayerHitReactionState - face=1.00,0.00
LOG  : Lua f:6> [ZWLAB] ZSTATE 3100 7 StaggerBackState - d=0.6 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:7> [ZWLAB] ZSTATE 3790 7 ZombieIdleState - d=1.4 hp=0.6 seen=1.0 dot=1.00
LOG  : Lua f:8> [ZWLAB] PSTATE 4500 IdleState - face=1.00,0.00
";
        let mut out = BTreeMap::new();
        durations(trace, &mut out);
        assert_eq!(out.get("hitReaction"), Some(&vec![1.8]));
        assert_eq!(out.get("shoveStagger").map(|v| (v[0] * 1000.0).round()), Some(690.0));
        assert_eq!(out.get("recoil"), Some(&vec![1.5]));
    }

    #[test]
    fn a_bump_is_timed_to_the_survivor_moving_again_and_a_fall_to_its_getting_up() {
        // A bump at 1000 walked out of at 1470; a bump at 2000 that falls (get-up at 3500) and
        // stands at 4670; a bump cut short by a bite is not counted.
        let trace = "\
x [ZWLAB] PSTATE 1000 BumpedState - face=1.00,0.00
x [ZWLAB] PSTATE 1470 PlayerMovementState - face=1.00,0.00
x [ZWLAB] PSTATE 2000 BumpedState - face=1.00,0.00
x [ZWLAB] PSTATE 3500 PlayerGetUpState - face=1.00,0.00
x [ZWLAB] PSTATE 4670 IdleState - face=1.00,0.00
x [ZWLAB] PSTATE 5000 BumpedState - face=1.00,0.00
x [ZWLAB] PSTATE 5300 PlayerHitReactionState - face=1.00,0.00
x [ZWLAB] PSTATE 6000 IdleState - face=1.00,0.00
";
        let mut out = BTreeMap::new();
        durations(trace, &mut out);
        assert_eq!(out.get("bump").map(|v| (v[0] * 1000.0).round()), Some(470.0));
        assert_eq!(out.get("fall").map(|v| (v[0] * 1000.0).round()), Some(2670.0));
        assert_eq!(out.get("bump").map(Vec::len), Some(1));
    }

    #[test]
    fn a_run_s_frame_rate_comes_from_its_frame_counter_and_stamps() {
        // 25 frames a second for a minute, then 5.
        let mut log = String::new();
        for k in 0..=60u64 {
            log.push_str(&format!("LOG  : Lua f:{} st:1,000> [ZWLAB] PSTATE {} IdleState - face=1,0\n", k * 25, 1_795_000_000_000 + k * 1000));
        }
        assert!((fps(&log).unwrap() - 25.0).abs() < 1e-9);
        let slow: String = (0..=60u64).map(|k| format!("LOG  : Lua f:{} st:1> [ZWLAB] ZSTATE {} 7 LungeState - d=1\n", k * 5, 1_795_000_000_000 + k * 1000)).collect();
        assert!((fps(&slow).unwrap() - 5.0).abs() < 1e-9);
    }

    #[test]
    fn the_game_build_is_read_from_the_client_log() {
        let log = "LOG  : General f:0> version=42.22.2 3d39148846 demo=false\n";
        assert_eq!(build(log).as_deref(), Some("42.22.2 3d39148846"));
        assert_eq!(build("no version here"), None);
    }

    #[test]
    fn readings_far_from_the_median_are_set_aside() {
        // Median 1.8: 0.72 is under half of it (another event cut the reaction short) and 4.0
        // over twice it (a zombie left standing); 1.64-3.3 are kept.
        let v = vec![0.72, 1.64, 1.7, 1.8, 1.85, 3.3, 4.0];
        let (kept, aside) = cluster(&v);
        assert_eq!(kept, vec![1.64, 1.7, 1.8, 1.85, 3.3]);
        assert_eq!(aside, 2);
    }

    #[test]
    fn percentiles_take_the_nearest_rank() {
        // 21 values 0.0, 0.1, ... 2.0: the 5th percentile is rank 1 (0.1), the median rank
        // 10 (1.0), the 95th rank 19 (1.9).
        let v: Vec<f64> = (0..21).map(|i| i as f64 / 10.0).collect();
        assert_eq!(percentile(&v, 0.05), 0.1);
        assert_eq!(percentile(&v, 0.5), 1.0);
        assert_eq!(percentile(&v, 0.95), 1.9);
    }
}
