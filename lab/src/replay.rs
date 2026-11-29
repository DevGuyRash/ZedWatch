//! Replay: the game's own moments played again in the arena, and the two set side by side.
//!
//! The lab's client writes a snapshot (`ZWLAB SNAP`) when ZedWatch takes control and every ten seconds while it keeps
//! it: the survivor, its character and weapon, the zombies about it, and the ground as the planner reads it. Each
//! becomes an arena scenario (tests/arena/Ground.lua draws its ground) played for WINDOW seconds, several rounds under
//! the usual case, and what came of it in the game over the same seconds (hits taken, zombies killed) is set beside
//! what came of it in the arena. Where the game took a hit the arena did not foresee, the model is kinder than the game
//! there: that is where it is to be mended, and nowhere else. What a snapshot cannot carry (zombies the lab spawns later
//! in waves) makes the arena's windows easier than the game's in the wave scenarios.

use crate::kahlua;
use crate::package;
use anyhow::{Context, Result, bail};
use std::fmt::Write as _;
use std::path::Path;

/// Seconds of play a snapshot is judged over, in the game and in the arena.
pub const WINDOW: f64 = 20.0;

struct Snap {
    line: usize,
    t: u64,
    fields: std::collections::HashMap<String, String>,
}

fn stamp(line: &str, key: &str) -> Option<u64> {
    let at = line.find(key)? + key.len();
    line[at..].split_whitespace().next()?.parse().ok()
}

fn read_log(dir: &Path) -> Result<String> {
    let plain = dir.join("client.log");
    if plain.is_file() {
        return Ok(String::from_utf8_lossy(&std::fs::read(&plain)?).into_owned());
    }
    // (The whole console where the run kept it: the game's own is started anew every few megabytes.)
    let full = dir.join("client-full.log.gz");
    let gz = if full.is_file() { full } else { dir.join("client.log.gz") };
    let out = std::process::Command::new("zcat").arg(&gz).output().with_context(|| format!("read {}", gz.display()))?;
    if !out.status.success() {
        bail!("no client log in {}", dir.display());
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

/// The scenario each line of the log belongs to: from the run's own output (`run.txt`), where each scenario's
/// result names the survivor's place as it ended, which the client's status line has too.
fn scenarios(dir: &Path, lines: &[&str]) -> Vec<(usize, String)> {
    let Ok(run) = std::fs::read_to_string(dir.join("run.txt")) else { return Vec::new() };
    // Each scenario's place is found in order; it ends at the last line with that place before the next one's first
    // (a survivor that stood still shows the same place many times over).
    let mut found: Vec<(usize, String, String)> = Vec::new();
    let mut from = 0;
    for l in run.lines() {
        let Some(rest) = l.strip_prefix("  ") else { continue };
        let Some((head, tail)) = rest.split_once(": ") else { continue };
        let Some(place) = tail.split(" | ").nth(1) else { continue };
        let key: String = place.split_whitespace().take(2).collect::<Vec<_>>().join(" ");
        if !key.starts_with("x=") {
            continue;
        }
        if let Some(k) = lines[from..].iter().position(|x| x.contains(&key)) {
            from += k;
            found.push((from, head.replace(" round ", "#"), key));
            from += 1;
        }
    }
    let mut ends = Vec::new();
    for (k, (first, name, key)) in found.iter().enumerate() {
        let next = found.get(k + 1).map(|f| f.0).unwrap_or(lines.len());
        let last = (*first..next).rev().find(|&i| lines[i].contains(key.as_str())).unwrap_or(*first);
        ends.push((last, name.clone()));
    }
    ends
}

fn lua_str(s: &str) -> String {
    format!("{s:?}")
}

pub fn run(dir: &Path, rounds: u32) -> Result<()> {
    let text = read_log(dir)?;
    let lines: Vec<&str> = text.lines().collect();
    let names = scenarios(dir, &lines);
    let name_at = |i: usize| names.iter().find(|(end, _)| *end >= i).map(|(_, n)| n.clone()).unwrap_or_else(|| "?".into());
    let mut snaps = Vec::new();
    for (i, l) in lines.iter().enumerate() {
        let Some(at) = l.find("[ZWLAB] SNAP ") else { continue };
        let rest = &l[at + 13..];
        let mut parts = rest.split_whitespace();
        let Some(t) = parts.next().and_then(|v| v.parse().ok()) else { continue };
        let fields = parts.filter_map(|p| p.split_once('=').map(|(k, v)| (k.to_string(), v.to_string()))).collect();
        snaps.push(Snap { line: i, t, fields });
    }
    if snaps.is_empty() {
        bail!("no snapshots in {} (the lab's client writes them while ZedWatch has control)", dir.display());
    }
    // What came of each in the game: hits and kills over the window, cut where the scenario ends.
    let window_ms = (WINDOW * 1000.0) as u64;
    let mut game = Vec::new();
    for s in &snaps {
        let end = names.iter().find(|(e, _)| *e >= s.line).map(|(e, _)| *e).unwrap_or(lines.len() - 1);
        let (mut hits, mut k0, mut k1, mut last) = (0u32, None, 0u32, s.t);
        for l in &lines[s.line..=end] {
            let t = stamp(l, "ACK ").or_else(|| stamp(l, "DAMAGE ").map(|_| last)).unwrap_or(last);
            last = t.max(last);
            if last > s.t + window_ms {
                break;
            }
            if l.contains("[ZWLAB] DAMAGE") {
                hits += 1;
            }
            if let Some(k) = l.split("kills=").nth(1).and_then(|v| v.split_whitespace().next()).and_then(|v| v.parse::<u32>().ok()) {
                if k0.is_none() {
                    k0 = Some(k);
                }
                k1 = k1.max(k);
            }
        }
        let full = last >= s.t + window_ms;
        game.push((hits, k1.saturating_sub(k0.unwrap_or(k1)), full));
    }
    // The snapshots as arena scenarios.
    let mut lua = String::from("-- Generated by `zw-lab replay` from this run's snapshots: do not edit.\nlocal S = {}\n");
    for (n, s) in snaps.iter().enumerate() {
        let f = &s.fields;
        let get = |k: &str| f.get(k).map(String::as_str).unwrap_or("");
        let me: Vec<f64> = get("me").split(',').filter_map(|v| v.parse().ok()).collect();
        let ch: Vec<i64> = get("ch").split(',').filter_map(|v| v.parse().ok()).collect();
        if me.len() < 5 || ch.len() < 6 {
            continue;
        }
        let mut grid: Vec<String> = get("grid").split('/').map(str::to_string).collect();
        let r = get("r").parse::<usize>().unwrap_or(12);
        let (fx, fy) = (me[0] - me[0].floor(), me[1] - me[1].floor());
        let start = grid.get(r).and_then(|row| row.chars().nth(r)).unwrap_or('.');
        if let Some(row) = grid.get_mut(r) {
            if row.len() > r {
                row.replace_range(r..r + 1, "@");
            }
        }
        let rows = |v: &[String]| v.iter().map(|x| lua_str(x)).collect::<Vec<_>>().join(", ");
        let east: Vec<String> = get("east").split('/').map(str::to_string).collect();
        let south: Vec<String> = get("south").split('/').map(str::to_string).collect();
        let mut zeds = Vec::new();
        for z in get("zeds").split(';').filter(|z| *z != "-" && !z.is_empty()) {
            let p: Vec<&str> = z.split(',').collect();
            if p.len() < 6 {
                continue;
            }
            let (Ok(dx), Ok(dy), Ok(class), Ok(hp)) = (p[0].parse::<f64>(), p[1].parse::<f64>(), p[2].parse::<usize>(), p[4].parse::<f64>()) else { continue };
            let flags = p[5];
            let kind = if flags.contains('c') { "crawler" } else { ["sprinter", "fast", "shambler", "crawler"].get(class.saturating_sub(1)).copied().unwrap_or("fast") };
            let walk = if p[3] == "-" || p[3] == "nil" { "nil".to_string() } else { lua_str(p[3]) };
            // (In a scenario that sets every zombie about hunting, every one is: the lab's own staging.)
            let notice = if flags.contains('t') || get("hunt") == "1" { "0" } else { "1000" };
            let health = if hp > 0.0 { format!("{hp}") } else { "nil".into() };
            zeds.push(format!("{{ x = {dx}, y = {dy}, kind = {kind:?}, walk = {walk}, health = {health}, noticeIn = {notice} }}"));
        }
        let weapon = get("w");
        writeln!(
            lua,
            "S[#S + 1] = {{ name = \"snap{n:03}\", profile = \"normal\", jitter = 0.02, seed = {seed}, duration = {WINDOW}, weapon = {weapon},\n    \
             character = {{ strength = {}, fitness = {}, nimble = {}, weaponLevel = {}, endurance = {}, heavy = {} }}, endurance = {}, level = {},\n    \
             at = {{ {fx}, {fy} }}, facing = {{ {}, {} }}, ground = {{ start = {start:?}, rows = {{ {} }}, east = {{ {} }}, south = {{ {} }} }},\n    \
             zeds = {{ {} }} }}",
            ch[0], ch[1], ch[2], ch[3], ch[4], ch[5], get("end").parse::<f64>().unwrap_or(1.0), get("level").parse::<i64>().unwrap_or(2), me[3], me[4],
            rows(&grid), rows(&east), rows(&south), zeds.join(", "),
            seed = 1000 + n,
            weapon = lua_str(weapon),
        )?;
    }
    lua.push_str("-- Weapons the arena does not know are played as an axe.\nlocal Arena = require \"Arena\"\nlocal known = {}\nfor _, w in ipairs(Arena.SCRIPTS) do known[w.name] = true end\nfor _, sc in ipairs(S) do if sc.weapon ~= \"hands\" and not known[sc.weapon] then sc.weapon = \"axe\" end end\nS.weaponChecks = {}\nreturn S\n");
    let module = dir.join("replays.lua");
    std::fs::write(&module, &lua)?;
    let output = kahlua::arena_fast_in(&dir.to_path_buf(), &["".into(), "".into(), rounds.to_string(), "0".into(), "".into(), "0".into(), "".into(), "replays".into()])?;
    let out = String::from_utf8_lossy(&output.stdout);
    let mut arena = std::collections::HashMap::new();
    for l in out.lines() {
        let mut w = l.split_whitespace();
        if w.next() != Some("ARENA") {
            continue;
        }
        let Some(name) = w.next() else { continue };
        let Some(sv) = l.split_whitespace().find(|x| x.contains('/') && x.chars().next().is_some_and(|c| c.is_ascii_digit())) else { continue };
        let Some((s, total)) = sv.split_once('/') else { continue };
        let kills = l.split("kills=").nth(1).and_then(|v| v.split('/').next()).and_then(|v| v.parse::<u32>().ok()).unwrap_or(0);
        if let (Ok(s), Ok(total)) = (s.parse::<u32>(), total.parse::<u32>()) {
            arena.insert(name.to_string(), (total - s, total, kills));
        }
    }
    // Side by side.
    // Whether the arena plays the decisions the game made: where the run was played on other code, what the two do
    // differently may be the decisions that changed since, not the model's fidelity.
    let played: Option<String> = std::fs::read_to_string(dir.join("session.json"))
        .ok()
        .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
        .and_then(|v| v.get("code").and_then(|c| c.as_str()).map(str::to_string));
    let now = package::code_print()?;
    let same = match &played {
        Some(c) if *c == now => format!("The run was played on the code this replay plays (mod code {now}): where the two part, the model is to be looked at."),
        Some(c) => format!("**The run was played on other code** (mod code {c}, this replay's {now}): where the two part, the decisions that changed since may be the cause, not the model's fidelity."),
        None => format!("**The run did not record what code it was played on** (this replay's: mod code {now}): where the two part, the decisions that changed since may be the cause, not the model's fidelity."),
    };
    let mut report = format!("# Replays of {}\n\n{same}\n\nEach snapshot played {rounds} rounds under the usual case, {WINDOW} s each, against the same {WINDOW} s in the game.\n\n| Snapshot | Scenario | Zombies | Game: hits, kills | Arena: rounds bitten, kills a round |\n|---|---|---|---|---|\n", dir.display());
    let (mut agree, mut kinder, mut harsher, mut judged) = (0, 0, 0, 0);
    let (mut gk, mut ak) = (0.0, 0.0);
    for (n, s) in snaps.iter().enumerate() {
        let key = format!("snap{n:03}");
        let Some(&(bitten, total, kills)) = arena.get(&key) else { continue };
        let (hits, gkills, full) = game[n];
        let zeds = s.fields.get("zeds").map(|z| if z == "-" { 0 } else { z.split(';').count() }).unwrap_or(0);
        let arena_hit = bitten * 2 > total;
        writeln!(report, "| {key} | {} | {zeds} | {hits}, {gkills}{} | {bitten} of {total}, {:.1} |", name_at(s.line), if full { "" } else { " (cut short)" }, kills as f64 / total.max(1) as f64)?;
        if !full {
            continue;
        }
        judged += 1;
        gk += gkills as f64;
        ak += kills as f64 / total.max(1) as f64;
        match (hits > 0, arena_hit) {
            (true, false) => kinder += 1,
            (false, true) => harsher += 1,
            _ => agree += 1,
        }
    }
    writeln!(report, "\nOf {judged} snapshots with a whole window in the game: the arena agrees on whether a hit comes in {agree}; it foresaw none where the game took one in {kinder} (the model kinder than the game), and most of its rounds were bitten where the game took none in {harsher}. Kills over the windows: {gk:.0} in the game, {ak:.1} in the arena on average.")?;
    std::fs::write(dir.join("replays.md"), &report)?;
    println!("REPLAY {judged} snapshots: agree {agree}, arena kinder {kinder}, arena harsher {harsher}; kills game {gk:.0}, arena {ak:.1}");
    println!("REPLAY report: {}", dir.join("replays.md").display());
    Ok(())
}
