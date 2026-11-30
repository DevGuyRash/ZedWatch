//! Locating the installed game and launching its bundled JVM.

use anyhow::{Context, Result, bail};
use std::path::{Path, PathBuf};
use std::process::Command;

/// The directory that contains `projectzomboid.jar` and `jre64/`.
pub fn game_dir(explicit: Option<&Path>) -> Result<PathBuf> {
    let candidates: Vec<PathBuf> = match explicit {
        Some(path) => vec![path.to_path_buf()],
        None => {
            let mut found = Vec::new();
            if let Some(env) = std::env::var_os("PZ_GAME_DIR") {
                found.push(PathBuf::from(env));
            }
            if let Some(home) = std::env::var_os("HOME") {
                found.push(
                    PathBuf::from(home)
                        .join(".local/share/Steam/steamapps/common/ProjectZomboid/projectzomboid"),
                );
            }
            found
        }
    };
    for candidate in candidates {
        for dir in [candidate.clone(), candidate.join("projectzomboid")] {
            if dir.join("projectzomboid.jar").is_file() && dir.join("jre64/bin/java").is_file() {
                return dir.canonicalize().context("canonicalize game dir");
            }
        }
    }
    bail!("Project Zomboid not found; pass --game or set PZ_GAME_DIR to the folder with projectzomboid.jar")
}

/// The CPU cores the lab's own tools may use (the arena, the tuner, the unit tests, the facts probe, the
/// compiler they start with): the machine is its user's, so they keep to two, one JVM at a time.
pub const TOOL_CORES: &str = "0,1";
/// ... and the threads a game session's software renderer takes of them.
pub const TOOL_THREADS: &str = "1";

/// `program` kept to TOOL_CORES, where `taskset` can.
fn pinned(program: &Path) -> Command {
    if !Command::new("taskset").arg("--version").output().is_ok_and(|o| o.status.success()) {
        return Command::new(program);
    }
    let mut command = Command::new("taskset");
    command.arg("-c").arg(tool_cores()).arg(program);
    command
}

/// The two cores the lab keeps to: TOOL_CORES, or those ZEDWATCH_CORES names (where something else is busy there).
fn tool_cores() -> String {
    std::env::var("ZEDWATCH_CORES").ok().filter(|v| !v.is_empty()).unwrap_or_else(|| TOOL_CORES.to_string())
}

/// How many cores those are, as `taskset` reads the list (`0,1`, `2-5`, `0-6:2`; each CPU counted once): what a tool may
/// run at once on them.
pub fn tool_core_count() -> usize {
    core_count(&tool_cores())
}

fn core_count(list: &str) -> usize {
    let mut cpus = std::collections::BTreeSet::new();
    for part in list.split(',').map(str::trim).filter(|p| !p.is_empty()) {
        let (range, stride) = part.split_once(':').map_or((part, 1), |(r, s)| (r, s.trim().parse::<usize>().unwrap_or(1).max(1)));
        match range.split_once('-') {
            Some((a, b)) => {
                if let (Ok(a), Ok(b)) = (a.trim().parse::<usize>(), b.trim().parse::<usize>()) {
                    cpus.extend((a..=b).step_by(stride));
                }
            }
            None => {
                if let Ok(a) = range.parse::<usize>() {
                    cpus.insert(a);
                }
            }
        }
    }
    cpus.len().max(1)
}

#[cfg(test)]
mod core_count_tests {
    #[test]
    fn counts_each_cpu_once_as_taskset_reads_the_list() {
        assert_eq!(super::core_count("0,1"), 2);
        assert_eq!(super::core_count("0,0"), 1);
        assert_eq!(super::core_count("2-5"), 4);
        assert_eq!(super::core_count("0-2:2"), 2);
        assert_eq!(super::core_count("0-6:2,1"), 5);
    }
}

/// ... and at the lowest priority.
pub fn tool(program: &Path) -> Command {
    let mut command = pinned(Path::new("nice"));
    command.args(["-n", "19"]).arg(program);
    command
}

/// A `java` command for the lab's own tools: the game's runtime, kept to TOOL_CORES and a collector with one thread.
pub fn tool_java(game: &Path) -> Command {
    launch(game, tool(&game.join("jre64/bin/java")), &["-XX:+UseSerialGC", "-XX:ActiveProcessorCount=2"])
}

/// A `java` command for a game session's server or client: the game's runtime with the launcher's module flags,
/// the pair kept to TOOL_CORES (a collector with one thread: the launcher's own takes as many as there are cores).
pub fn java(game: &Path) -> Command {
    launch(game, pinned(&game.join("jre64/bin/java")), &["-XX:+UseSerialGC", "-XX:ActiveProcessorCount=2"])
}

/// Inherited JVM option variables are removed so the user's own tooling cannot leak in.
fn launch(game: &Path, mut command: Command, options: &[&str]) -> Command {
    for key in ["JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "_JAVA_OPTIONS", "JAVA_OPTS", "CLASSPATH", "LD_PRELOAD"] {
        command.env_remove(key);
    }
    command.env(
        "LD_LIBRARY_PATH",
        format!("{0}:{0}/natives:{0}/jre64/lib", game.display()),
    );
    command.current_dir(game);
    command.args(options);
    command.args([
        "--enable-native-access=ALL-UNNAMED",
        "--add-exports=java.base/jdk.internal.misc=ALL-UNNAMED",
        "-Djava.library.path=.:natives",
    ]);
    command
}

/// The `id=` line of a mod's Build 42 `mod.info`.
pub fn mod_id(mod_root: &Path) -> Result<String> {
    let info = std::fs::read_to_string(mod_root.join("42/mod.info"))
        .with_context(|| format!("read {}/42/mod.info", mod_root.display()))?;
    info.lines()
        .find_map(|line| line.strip_prefix("id=").map(|id| id.trim().to_string()))
        .with_context(|| format!("no id= in {}/42/mod.info", mod_root.display()))
}
