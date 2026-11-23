//! Running the pure-logic Lua unit tests inside the game's Kahlua interpreter.

use crate::{game, package};
use anyhow::{Context, Result, bail};
use std::path::Path;
use std::process::Command;

/// Compile the Kahlua runner against the game's jar; returns the classpath to run it with.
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
        .status()
        .context("javac is required to host the Kahlua runner")?;
    if !status.success() {
        bail!("javac failed for KahluaRunner");
    }
    Ok(format!("{}:{}", classes.display(), game_dir.join("projectzomboid.jar").display()))
}

/// Run the arena (tests/arena/run.lua): whole fights in the hermetic Sim world with
/// ZedWatch's decision code in the loop, under the doom rules, each scenario for `rounds`
/// rounds from round `first` (round 0 as written, later ones reseeded and rearranged). Fails
/// when a scenario survives fewer rounds than tests/arena/baseline.lua records, or, for any
/// other selection of rounds, when any round is lost.
pub fn arena(game_dir: &Path, filter: Option<&str>, trace: &str, rounds: u32, first: u32) -> Result<()> {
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
        .output()?;
    let text = String::from_utf8_lossy(&output.stdout);
    for line in text.lines().filter(|l| l.starts_with("ARENA ") || l.starts_with("TRACE ")) {
        println!("{line}");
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
