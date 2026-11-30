//! Assembling the Workshop-layout package from `mod/ZedWatch`.

use anyhow::{Context, Result, bail};
use std::path::{Path, PathBuf};
use std::process::Command;

pub const MOD_ID: &str = "ZedWatch";

pub fn repo_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).parent().expect("lab is inside the repo").to_path_buf()
}

pub fn mod_source() -> PathBuf {
    repo_root().join("mod").join(MOD_ID)
}

/// Every file under `root`, sorted, rejecting symlinks so the package holds real bytes.
pub fn files(root: &Path) -> Result<Vec<PathBuf>> {
    let mut out = Vec::new();
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        for entry in std::fs::read_dir(&dir).with_context(|| format!("read {}", dir.display()))? {
            let path = entry?.path();
            let meta = std::fs::symlink_metadata(&path)?;
            if meta.file_type().is_symlink() {
                bail!("symlink in package input: {}", path.display());
            }
            if meta.is_dir() {
                stack.push(path);
            } else {
                out.push(path);
            }
        }
    }
    out.sort();
    Ok(out)
}

/// A fingerprint of the mod's code as it is now (FNV-1a over every file's path within the mod and its bytes, in order):
/// what a run records it was played on, so that a replay of it can say whether it plays the same decisions.
pub fn code_print() -> Result<String> {
    let root = mod_source();
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    let mut eat = |bytes: &[u8]| {
        for b in bytes {
            h ^= u64::from(*b);
            h = h.wrapping_mul(0x0100_0000_01b3);
        }
    };
    for path in files(&root)? {
        eat(path.strip_prefix(&root).unwrap_or(&path).to_string_lossy().as_bytes());
        eat(&std::fs::read(&path).with_context(|| format!("read {}", path.display()))?);
    }
    Ok(format!("{h:016x}"))
}

/// Reject anything a client-only Lua mod should not ship, then syntax-check its Lua.
fn validate(source: &Path, files: &[PathBuf]) -> Result<()> {
    let mut lua = Vec::new();
    for path in files {
        let rel = path.strip_prefix(source)?.to_string_lossy().replace('\\', "/");
        let allowed = rel.ends_with("mod.info")
            || rel.ends_with(".png")
            || (rel.ends_with(".lua") && rel.starts_with("common/media/lua/client/"))
            || (rel.ends_with(".txt") && rel.starts_with("common/media/lua/shared/Translate/"));
        if !allowed {
            bail!("unsupported package input (client Lua, translations, mod.info and png only): {rel}");
        }
        if rel.ends_with(".lua") {
            lua.push(path.clone());
        }
    }
    if lua.is_empty() {
        bail!("no client Lua found under {}", source.display());
    }
    match Command::new("luac5.1").arg("-p").args(&lua).status() {
        Ok(status) if status.success() => Ok(()),
        Ok(status) => bail!("luac5.1 rejected the mod Lua ({status})"),
        Err(_) => {
            eprintln!("note: luac5.1 not found; the Kahlua unit run remains the syntax gate");
            Ok(())
        }
    }
}

/// Build `<out>/Contents/mods/ZedWatch` plus the Workshop item's preview and `workshop.txt`, so that `<out>` is a
/// Workshop folder the game's uploader and the shared publisher both take. Returns the mod root.
pub fn build(out: &Path) -> Result<PathBuf> {
    let source = mod_source();
    let inputs = files(&source)?;
    validate(&source, &inputs)?;
    if out.exists() {
        std::fs::remove_dir_all(out).with_context(|| format!("clear {}", out.display()))?;
    }
    let mod_root = out.join("Contents/mods").join(MOD_ID);
    for path in &inputs {
        let target = mod_root.join(path.strip_prefix(&source)?);
        std::fs::create_dir_all(target.parent().unwrap())?;
        std::fs::copy(path, &target)?;
    }
    std::fs::copy(repo_root().join("LICENSE"), mod_root.join("LICENSE"))?;
    for name in ["preview.png", "workshop.txt"] {
        let asset = repo_root().join("workshop").join(name);
        if asset.is_file() {
            std::fs::copy(&asset, out.join(name))?;
        }
    }
    Ok(mod_root)
}

/// Copy a directory tree (fixtures and packages into disposable caches).
pub fn copy_tree(from: &Path, to: &Path) -> Result<()> {
    for path in files(from)? {
        let target = to.join(path.strip_prefix(from)?);
        std::fs::create_dir_all(target.parent().unwrap())?;
        std::fs::copy(&path, &target).with_context(|| format!("copy {}", path.display()))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_code_print_is_one_fingerprint_of_the_mod_as_it_is() {
        let (a, b) = (code_print().unwrap(), code_print().unwrap());
        assert_eq!(a, b, "the same code prints the same");
        assert_eq!(a.len(), 16);
        assert!(a.chars().all(|c| c.is_ascii_hexdigit()));
    }
}
