//! Running the pure-logic Lua unit tests inside the game's Kahlua interpreter.

use crate::{game, package};
use anyhow::{Context, Result, bail};
use std::path::Path;
use std::process::Command;

/// Compile the Kahlua runner and the facts probe against the game's jar; returns the
/// classpath to run them with.
fn runner(game_dir: &Path) -> Result<String> {
    let root = package::repo_root();
    let classes = root.join("target/kahlua");
    std::fs::create_dir_all(&classes)?;
    let status = Command::new("javac")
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
    let output = game::java(game_dir).arg("-cp").arg(&classpath).arg("FactsProbe").output()?;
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

pub fn arena(game_dir: &Path, filter: Option<&str>, trace: &str, rounds: u32, first: u32, weapon: &str, hunt: u32) -> Result<()> {
    let classpath = runner(game_dir)?;
    let root = package::repo_root();
    let modules = package::mod_source().join("common/media/lua/client");
    let output = game::java(game_dir)
        .arg("-cp")
        .arg(&classpath)
        .arg("KahluaRunner")
        .arg(&modules)
        .arg(root.join("tests/arena"))
        .arg("run.lua")
        .arg(filter.unwrap_or(""))
        .arg(trace)
        .arg(rounds.to_string())
        .arg(first.to_string())
        .arg(weapon)
        .arg(hunt.to_string())
        .output()?;
    let text = String::from_utf8_lossy(&output.stdout);
    let mut found = Vec::new();
    for line in text.lines().filter(|l| {
        l.starts_with("ARENA ") || l.starts_with("TRACE ") || l.starts_with("WEAPON ") || l.starts_with("HUNTED ")
    }) {
        println!("{line}");
        if let Some(rest) = line.strip_prefix("HUNTED ") {
            let mut parts = rest.split_whitespace();
            if let (Some(sc), Some(round)) = (parts.next(), parts.next().and_then(|r| r.parse::<u32>().ok())) {
                found.push((sc.to_string(), round));
            }
        }
    }
    if hunt > 0 && output.status.success() {
        record_hunted(&found)?;
    }
    if !output.status.success() || !text.contains("KAHLUA PASS run.lua") {
        let err = String::from_utf8_lossy(&output.stderr);
        let reason = err
            .lines()
            .find(|l| l.contains("not survived") || l.contains("below the recorded baseline") || l.contains("Exception"))
            .unwrap_or("the arena failed");
        bail!("{reason}");
    }
    Ok(())
}

pub fn run(game_dir: &Path, filter: Option<&str>) -> Result<()> {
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
        let output = game::java(game_dir)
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
