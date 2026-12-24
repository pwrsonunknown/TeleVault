use anyhow::{Context, Result};
use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use walkdir::WalkDir;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

/// Archives a local directory into a deterministic `.zip` file at `dest_zip`
/// before uploading to Telegram.
pub fn zip_directory(source_dir: &Path, dest_zip: &Path) -> Result<u64> {
    if let Some(parent) = dest_zip.parent() {
        fs::create_dir_all(parent)?;
    }
    let file = File::create(dest_zip).context("failed to create zip archive")?;
    let mut zip = ZipWriter::new(file);
    let options = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);

    let mut buf = [0u8; 64 * 1024];
    for entry in WalkDir::new(source_dir).min_depth(1) {
        let entry = entry?;
        let path = entry.path();
        let rel = path
            .strip_prefix(source_dir)?
            .to_string_lossy()
            .replace('\\', "/");

        if entry.file_type().is_dir() {
            zip.add_directory(format!("{rel}/"), options)?;
        } else if entry.file_type().is_file() {
            zip.start_file(&rel, options)?;
            let mut f = File::open(path)?;
            loop {
                let n = f.read(&mut buf)?;
                if n == 0 {
                    break;
                }
                zip.write_all(&buf[..n])?;
            }
        }
    }

    zip.finish()?;
    let size = fs::metadata(dest_zip)?.len();
    Ok(size)
}

pub fn temp_zip_path(staging_dir: &Path, folder_name: &str, job_id: &str) -> PathBuf {
    staging_dir.join(format!("{folder_name}_{job_id}.zip"))
}
