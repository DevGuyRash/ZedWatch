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

/// A `java` command using the game's bundled runtime with the launcher's module flags.
/// Inherited JVM option variables are removed so the user's own tooling cannot leak in.
pub fn java(game: &Path) -> Command {
    let mut command = Command::new(game.join("jre64/bin/java"));
    for key in ["JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "_JAVA_OPTIONS", "JAVA_OPTS", "CLASSPATH", "LD_PRELOAD"] {
        command.env_remove(key);
    }
    command.env(
        "LD_LIBRARY_PATH",
        format!("{0}:{0}/natives:{0}/jre64/lib", game.display()),
    );
    command.current_dir(game);
    command.args([
        "-XX:+UseZGC",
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
