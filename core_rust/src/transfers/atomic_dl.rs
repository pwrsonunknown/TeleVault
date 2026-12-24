use anyhow::{anyhow, Context, Result};
use sha2::{Digest, Sha256};
use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};

/// Writes downloaded bytes to a `.tv-dl-tmp` sibling file, verifies exact byte count
/// (and optional SHA-256 digest), and atomically renames to `final_dest`.
pub struct AtomicTempDownloader {
    temp_path: PathBuf,
    final_dest: PathBuf,
    file: Option<File>,
    bytes_written: u64,
    hasher: Sha256,
}

impl AtomicTempDownloader {
    pub fn create(final_dest: &Path) -> Result<Self> {
        if let Some(parent) = final_dest.parent() {
            fs::create_dir_all(parent)?;
        }
        let file_name = final_dest
            .file_name()
            .and_then(|n| n.to_str())
            .ok_or_else(|| anyhow!("invalid destination filename"))?;
        let temp_path = final_dest.with_file_name(format!("{file_name}.tv-dl-tmp"));
        let file = File::create(&temp_path).context("failed to create atomic temp file")?;

        Ok(Self {
            temp_path,
            final_dest: final_dest.to_path_buf(),
            file: Some(file),
            bytes_written: 0,
            hasher: Sha256::new(),
        })
    }

    pub fn write_chunk(&mut self, data: &[u8]) -> Result<()> {
        let f = self
            .file
            .as_mut()
            .ok_or_else(|| anyhow!("downloader already finalized"))?;
        f.write_all(data)?;
        self.hasher.update(data);
        self.bytes_written += data.len() as u64;
        Ok(())
    }

    pub fn bytes_written(&self) -> u64 {
        self.bytes_written
    }

    pub fn commit(
        mut self,
        expected_bytes: u64,
        expected_sha256_hex: Option<&str>,
    ) -> Result<PathBuf> {
        if let Some(mut f) = self.file.take() {
            f.flush()?;
            f.sync_all()?;
        }

        if self.bytes_written != expected_bytes {
            let _ = fs::remove_file(&self.temp_path);
            return Err(anyhow!(
                "download byte-size verification failed: wrote {} bytes, expected {} bytes",
                self.bytes_written,
                expected_bytes
            ));
        }

        if let Some(expected_hash) = expected_sha256_hex {
            let actual = hex::encode(self.hasher.finalize_reset());
            if !actual.eq_ignore_ascii_case(expected_hash) {
                let _ = fs::remove_file(&self.temp_path);
                return Err(anyhow!(
                    "download SHA-256 verification failed: got {actual}, expected {expected_hash}"
                ));
            }
        }

        if self.final_dest.exists() {
            fs::remove_file(&self.final_dest)?;
        }
        fs::rename(&self.temp_path, &self.final_dest)?;
        Ok(self.final_dest.clone())
    }
}

impl Drop for AtomicTempDownloader {
    fn drop(&mut self) {
        if self.file.is_some() {
            self.file.take();
            let _ = fs::remove_file(&self.temp_path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    #[test]
    fn atomic_download_verifies_exact_size_and_renames() {
        let dir = std::env::temp_dir().join(format!("tv_test_{}", Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        let dest = dir.join("sample.bin");

        let mut dl = AtomicTempDownloader::create(&dest).unwrap();
        dl.write_chunk(b"hello ").unwrap();
        dl.write_chunk(b"televault").unwrap();
        dl.commit(15, None).unwrap();

        assert!(dest.exists());
        assert_eq!(fs::read(&dest).unwrap(), b"hello televault");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn atomic_download_deletes_temp_on_size_mismatch() {
        let dir = std::env::temp_dir().join(format!("tv_test_{}", Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        let dest = dir.join("bad.bin");
        let tmp = dir.join("bad.bin.tv-dl-tmp");

        let mut dl = AtomicTempDownloader::create(&dest).unwrap();
        dl.write_chunk(b"short").unwrap();
        assert!(dl.commit(999, None).is_err());
        assert!(!dest.exists());
        assert!(!tmp.exists());
        let _ = fs::remove_dir_all(&dir);
    }
}
