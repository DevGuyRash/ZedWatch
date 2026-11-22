//! Scenario catalog and runner (filled in once the probe establishes the game boundary).

use anyhow::Result;
use std::path::{Path, PathBuf};

pub struct Scenario {
    pub name: &'static str,
    pub summary: &'static str,
}

pub fn catalog() -> Vec<Scenario> {
    Vec::new()
}

pub fn run(_game: &Path, _evidence: &Path, _fixtures: &[PathBuf], _scenarios: &[Scenario], _rounds: u32) -> Result<()> {
    anyhow::bail!("scenario runner not implemented yet")
}
