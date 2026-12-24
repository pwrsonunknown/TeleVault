use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs::File;
use std::io::Read;
use std::path::Path;
use std::time::UNIX_EPOCH;
use walkdir::WalkDir;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TreeNode {
    pub rel_path: String,
    pub is_dir: bool,
    pub size_bytes: u64,
    pub mtime_unix: i64,
    pub sha256_hex: Option<String>,
    pub remote_entry_id: Option<String>,
}

/// Builds a normalized relative-path tree snapshot of a local directory.
/// Ignores transient TeleVault temp files (`.tv-dl-tmp`, `.td-sync-tmp`).
pub fn scan_local_tree(root_dir: &Path, hash_files: bool) -> anyhow::Result<BTreeMap<String, TreeNode>> {
    let mut map = BTreeMap::new();
    if !root_dir.exists() {
        return Ok(map);
    }

    for entry in WalkDir::new(root_dir).min_depth(1) {
        let entry = entry?;
        let path = entry.path();
        let file_name = entry.file_name().to_string_lossy();
        if file_name.ends_with(".tv-dl-tmp") || file_name.ends_with(".td-sync-tmp") {
            continue;
        }
        let rel = path
            .strip_prefix(root_dir)?
            .to_string_lossy()
            .replace('\\', "/");
        if rel.is_empty() {
            continue;
        }
        let meta = entry.metadata()?;
        let is_dir = meta.is_dir();
        let mtime_unix = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        let size_bytes = if is_dir { 0 } else { meta.len() };
        let sha256_hex = if !is_dir && hash_files {
            Some(hash_file_sha256(path)?)
        } else {
            None
        };

        map.insert(
            rel.clone(),
            TreeNode {
                rel_path: rel,
                is_dir,
                size_bytes,
                mtime_unix,
                sha256_hex,
                remote_entry_id: None,
            },
        );
    }
    Ok(map)
}

pub fn hash_file_sha256(path: &Path) -> anyhow::Result<String> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex::encode(hasher.finalize()))
}
