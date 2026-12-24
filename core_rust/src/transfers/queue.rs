use crate::crypto::argon2_aes::{decrypt_reader_to_writer, encrypt_reader_to_writer};
use crate::db::repo::{DatabaseRepo, DriveEntryRecord, TransferJobRecord};
use crate::mtproto::chunked_io::TELEGRAM_MAX_OBJECT_BYTES;
use crate::mtproto::client::MtprotoService;
use crate::mtproto::remote_url::download_remote_url_resumable;
use crate::transfers::atomic_dl::AtomicTempDownloader;
use crate::transfers::zip_bundle::{temp_zip_path, zip_directory};
use anyhow::{anyhow, Result};
use chrono::Utc;
use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{BufReader, BufWriter};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::{Arc, Mutex};
use tokio::sync::{broadcast, Semaphore};
use uuid::Uuid;

#[derive(Debug, Clone)]
pub struct TransferProgressEvent {
    pub jobs: Vec<TransferJobRecord>,
    pub active_uploads: u8,
    pub active_downloads: u8,
}

pub struct TransferQueueManager {
    repo: DatabaseRepo,
    mtproto: Arc<MtprotoService>,
    staging_dir: PathBuf,
    upload_limit: Arc<AtomicU8>,
    download_limit: Arc<AtomicU8>,
    active_uploads: Arc<AtomicU8>,
    active_downloads: Arc<AtomicU8>,
    upload_sem: Arc<tokio::sync::RwLock<Arc<Semaphore>>>,
    download_sem: Arc<tokio::sync::RwLock<Arc<Semaphore>>>,
    cancel_flags: Arc<Mutex<HashMap<String, Arc<AtomicBool>>>>,
    events_tx: broadcast::Sender<TransferProgressEvent>,
}

impl TransferQueueManager {
    pub fn new(repo: DatabaseRepo, mtproto: Arc<MtprotoService>, staging_dir: PathBuf) -> Self {
        let _ = fs::create_dir_all(&staging_dir);
        let (events_tx, _) = broadcast::channel(64);
        Self {
            repo,
            mtproto,
            staging_dir,
            upload_limit: Arc::new(AtomicU8::new(2)),
            download_limit: Arc::new(AtomicU8::new(3)),
            active_uploads: Arc::new(AtomicU8::new(0)),
            active_downloads: Arc::new(AtomicU8::new(0)),
            upload_sem: Arc::new(tokio::sync::RwLock::new(Arc::new(Semaphore::new(2)))),
            download_sem: Arc::new(tokio::sync::RwLock::new(Arc::new(Semaphore::new(3)))),
            cancel_flags: Arc::new(Mutex::new(HashMap::new())),
            events_tx,
        }
    }

    pub fn subscribe(&self) -> broadcast::Receiver<TransferProgressEvent> {
        self.events_tx.subscribe()
    }

    pub async fn set_concurrency(&self, max_uploads: u8, max_downloads: u8) {
        let up = max_uploads.clamp(1, 8);
        let dl = max_downloads.clamp(1, 8);
        self.upload_limit.store(up, Ordering::Relaxed);
        self.download_limit.store(dl, Ordering::Relaxed);
        *self.upload_sem.write().await = Arc::new(Semaphore::new(up as usize));
        *self.download_sem.write().await = Arc::new(Semaphore::new(dl as usize));
    }

    pub fn cancel_job(&self, job_id: &str) -> Result<()> {
        if let Some(flag) = self.cancel_flags.lock().unwrap().get(job_id) {
            flag.store(true, Ordering::Relaxed);
        }
        if let Some(mut job) = self
            .repo
            .list_transfer_jobs()?
            .into_iter()
            .find(|j| j.id == job_id)
        {
            job.state = "cancelled".into();
            self.repo.upsert_transfer_job(&job)?;
            self.broadcast_snapshot();
        }
        Ok(())
    }

    pub fn pause_job(&self, job_id: &str) -> Result<()> {
        if let Some(flag) = self.cancel_flags.lock().unwrap().get(job_id) {
            flag.store(true, Ordering::Relaxed);
        }
        if let Some(mut job) = self
            .repo
            .list_transfer_jobs()?
            .into_iter()
            .find(|j| j.id == job_id)
        {
            if matches!(job.state.as_str(), "queued" | "running" | "flood_wait") {
                job.state = "paused".into();
                self.repo.upsert_transfer_job(&job)?;
                self.broadcast_snapshot();
            }
        }
        Ok(())
    }

    pub fn resume_job(self: &Arc<Self>, job_id: &str) -> Result<()> {
        let Some(mut job) = self
            .repo
            .list_transfer_jobs()?
            .into_iter()
            .find(|j| j.id == job_id)
        else {
            return Err(anyhow!("transfer job not found"));
        };
        if !matches!(job.state.as_str(), "paused" | "failed") {
            return Ok(());
        }
        job.state = "queued".into();
        job.error_message = None;
        self.repo.upsert_transfer_job(&job)?;
        self.broadcast_snapshot();

        let mgr = Arc::clone(self);
        tokio::spawn(async move {
            match job.kind.as_str() {
                "download" => mgr.run_download_job(job).await,
                "remote_url_upload" => {
                    let max = job.bytes_total.max(TELEGRAM_MAX_OBJECT_BYTES);
                    mgr.run_remote_url_job(job, max).await;
                }
                _ => mgr.run_upload_job(job).await,
            }
        });
        Ok(())
    }

    pub fn enqueue_upload(
        self: &Arc<Self>,
        local_path: String,
        root_id: String,
        parent_id: Option<String>,
        zip_if_folder: bool,
        chunk_over_2gb: bool,
        vault_id: Option<String>,
    ) -> Result<String> {
        let path = PathBuf::from(&local_path);
        if path.is_dir() && !zip_if_folder {
            let folder_name = path
                .file_name()
                .and_then(|n| n.to_str())
                .filter(|s| !s.is_empty())
                .unwrap_or("Uploaded Folder")
                .to_string();
            let top_folder = self.repo.ensure_virtual_folder(
                &root_id,
                parent_id.as_deref(),
                &folder_name,
            )?;
            let mut dir_map: HashMap<PathBuf, String> = HashMap::new();
            dir_map.insert(path.clone(), top_folder.id.clone());

            let mut last_id = top_folder.id.clone();
            for entry in walkdir::WalkDir::new(&path)
                .min_depth(1)
                .sort_by_file_name()
                .into_iter()
                .filter_map(|e| e.ok())
            {
                let p = entry.path().to_path_buf();
                let mapped_parent = p
                    .parent()
                    .and_then(|pp| dir_map.get(pp).cloned())
                    .or_else(|| Some(top_folder.id.clone()));
                let fname = p
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or("item");
                if entry.file_type().is_dir() {
                    if let Ok(vf) = self.repo.ensure_virtual_folder(
                        &root_id,
                        mapped_parent.as_deref(),
                        fname,
                    ) {
                        dir_map.insert(p, vf.id);
                    }
                } else if entry.file_type().is_file() {
                    last_id = self.enqueue_single_upload_job(
                        p.to_string_lossy().to_string(),
                        root_id.clone(),
                        mapped_parent,
                        false,
                        chunk_over_2gb,
                        vault_id.clone(),
                    )?;
                }
            }
            self.broadcast_snapshot();
            return Ok(last_id);
        }

        self.enqueue_single_upload_job(
            local_path,
            root_id,
            parent_id,
            zip_if_folder,
            chunk_over_2gb,
            vault_id,
        )
    }

    fn enqueue_single_upload_job(
        self: &Arc<Self>,
        local_path: String,
        root_id: String,
        parent_id: Option<String>,
        zip_if_folder: bool,
        chunk_over_2gb: bool,
        vault_id: Option<String>,
    ) -> Result<String> {
        let path = PathBuf::from(&local_path);
        let name = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("upload.bin")
            .to_string();
        let total = if path.is_file() {
            fs::metadata(&path)?.len()
        } else {
            0
        };
        let job_id = Uuid::new_v4().to_string();
        let job = TransferJobRecord {
            id: job_id.clone(),
            kind: "upload".into(),
            root_id,
            parent_id,
            entry_id: None,
            local_path: Some(local_path),
            remote_url: None,
            name,
            bytes_done: 0,
            bytes_total: total,
            part_index: 0,
            part_total: 1,
            zip_if_folder,
            chunk_over_2gb,
            vault_id,
            state: "queued".into(),
            error_message: None,
            retry_count: 0,
            next_retry_unix: None,
        };
        self.repo.upsert_transfer_job(&job)?;
        self.broadcast_snapshot();

        let mgr = Arc::clone(self);
        tokio::spawn(async move {
            mgr.run_upload_job(job).await;
        });
        Ok(job_id)
    }

    pub fn enqueue_remote_url_upload(
        self: &Arc<Self>,
        url: String,
        root_id: String,
        parent_id: Option<String>,
        max_bytes: u64,
        vault_id: Option<String>,
    ) -> Result<String> {
        let job_id = Uuid::new_v4().to_string();
        let job = TransferJobRecord {
            id: job_id.clone(),
            kind: "remote_url_upload".into(),
            root_id,
            parent_id,
            entry_id: None,
            local_path: None,
            remote_url: Some(url),
            name: "Remote URL Transfer".into(),
            bytes_done: 0,
            bytes_total: max_bytes.min(TELEGRAM_MAX_OBJECT_BYTES),
            part_index: 0,
            part_total: 1,
            zip_if_folder: false,
            chunk_over_2gb: true,
            vault_id,
            state: "queued".into(),
            error_message: None,
            retry_count: 0,
            next_retry_unix: None,
        };
        self.repo.upsert_transfer_job(&job)?;
        self.broadcast_snapshot();

        let mgr = Arc::clone(self);
        tokio::spawn(async move {
            mgr.run_remote_url_job(job, max_bytes).await;
        });
        Ok(job_id)
    }

    pub fn enqueue_download(
        self: &Arc<Self>,
        entry_id: String,
        dest_dir: String,
    ) -> Result<String> {
        let entry = self
            .repo
            .get_entry(&entry_id)?
            .ok_or_else(|| anyhow!("entry not found: {entry_id}"))?;
        let job_id = Uuid::new_v4().to_string();
        let safe_name = sanitize_windows_filename(&entry.name);
        let dest_path = PathBuf::from(&dest_dir).join(&safe_name);
        let job = TransferJobRecord {
            id: job_id.clone(),
            kind: "download".into(),
            root_id: entry.root_id.clone(),
            parent_id: entry.parent_id.clone(),
            entry_id: Some(entry_id),
            local_path: Some(dest_path.to_string_lossy().to_string()),
            remote_url: None,
            name: entry.name.clone(),
            bytes_done: 0,
            bytes_total: entry.size_bytes,
            part_index: 0,
            part_total: entry.chunk_count,
            zip_if_folder: false,
            chunk_over_2gb: false,
            vault_id: entry.vault_id,
            state: "queued".into(),
            error_message: None,
            retry_count: 0,
            next_retry_unix: None,
        };
        self.repo.upsert_transfer_job(&job)?;
        self.broadcast_snapshot();

        let mgr = Arc::clone(self);
        tokio::spawn(async move {
            mgr.run_download_job(job).await;
        });
        Ok(job_id)
    }

    async fn run_upload_job(self: Arc<Self>, mut job: TransferJobRecord) {
        let sem = self.upload_sem.read().await.clone();
        let _permit = sem.acquire_owned().await.ok();
        self.active_uploads.fetch_add(1, Ordering::Relaxed);
        let cancel = Arc::new(AtomicBool::new(false));
        self.cancel_flags
            .lock()
            .unwrap()
            .insert(job.id.clone(), Arc::clone(&cancel));

        let res = self.execute_upload(&mut job, &cancel).await;
        self.active_uploads.fetch_sub(1, Ordering::Relaxed);
        self.cancel_flags.lock().unwrap().remove(&job.id);

        if let Err(e) = res {
            job.state = if cancel.load(Ordering::Relaxed) {
                "cancelled".into()
            } else {
                "failed".into()
            };
            job.error_message = Some(e.to_string());
        } else {
            job.state = "completed".into();
            job.bytes_done = job.bytes_total;
        }
        let _ = self.repo.upsert_transfer_job(&job);
        self.broadcast_snapshot();
    }

    async fn execute_upload(
        &self,
        job: &mut TransferJobRecord,
        cancel: &AtomicBool,
    ) -> Result<()> {
        let src = PathBuf::from(
            job.local_path
                .as_deref()
                .ok_or_else(|| anyhow!("missing local_path"))?,
        );
        let mut temp_files: Vec<PathBuf> = Vec::new();
        let mut display_name = job.name.clone();
        let mut upload_source = src.clone();

        if src.is_dir() {
            if !job.zip_if_folder {
                return Err(anyhow!(
                    "directory upload requires zip_if_folder or recursive folder traversal"
                ));
            }
            let zip_path = temp_zip_path(&self.staging_dir, &display_name, &job.id);
            let sz = zip_directory(&src, &zip_path)?;
            temp_files.push(zip_path.clone());
            upload_source = zip_path;
            display_name = format!("{display_name}.zip");
            job.name = display_name.clone();
            job.bytes_total = sz;
        }

        let original_size = fs::metadata(&upload_source)?.len();
        job.bytes_total = original_size;

        if let Some(vault_id) = &job.vault_id {
            let dek = {
                let guard = self.mtproto.unlocked_vault_deks.read().unwrap();
                guard
                    .get(vault_id)
                    .cloned()
                    .ok_or_else(|| anyhow!("vault {vault_id} is locked; unlock before uploading"))?
            };
            let enc_path = self.staging_dir.join(format!("{}.tvenc", job.id));
            let reader = BufReader::new(File::open(&upload_source)?);
            let writer = BufWriter::new(File::create(&enc_path)?);
            let enc_size = encrypt_reader_to_writer(&dek, original_size, reader, writer)?;
            temp_files.push(enc_path.clone());
            upload_source = enc_path;
            job.bytes_total = enc_size;
        }

        if cancel.load(Ordering::Relaxed) {
            cleanup_temps(&temp_files);
            return Err(anyhow!("upload cancelled"));
        }

        job.state = "running".into();
        let _ = self.repo.upsert_transfer_job(job);
        self.broadcast_snapshot();

        let root_id = job.root_id.clone();
        let upload_res = self
            .mtproto
            .upload_local_file_parts(
                &root_id,
                &upload_source,
                &display_name,
                job.chunk_over_2gb,
                |done, total, p_idx, p_tot| {
                    job.bytes_done = done;
                    job.bytes_total = total;
                    job.part_index = p_idx;
                    job.part_total = p_tot;
                    let _ = self.repo.upsert_transfer_job(job);
                    self.broadcast_snapshot();
                },
            )
            .await;

        cleanup_temps(&temp_files);
        let (primary_msg_id, parts) = upload_res?;

        let now = Utc::now().timestamp();
        let mime = mime_guess::from_path(&display_name)
            .first_or_octet_stream()
            .to_string();
        let entry = DriveEntryRecord {
            id: Uuid::new_v4().to_string(),
            root_id: job.root_id.clone(),
            parent_id: job.parent_id.clone(),
            name: display_name,
            is_dir: false,
            size_bytes: original_size,
            mime_type: mime,
            sha256_hex: None,
            modified_unix: now,
            created_unix: now,
            vault_id: job.vault_id.clone(),
            is_chunked: parts.len() > 1,
            chunk_count: parts.len() as u32,
            chunk_manifest_json: Some(serde_json::to_string(&parts)?),
            telegram_msg_id: Some(primary_msg_id),
            telegram_file_id: None,
            has_thumbnail: false,
            is_starred: false,
            trashed_at: None,
        };
        self.repo.insert_entry(&entry)?;
        job.entry_id = Some(entry.id);
        Ok(())
    }

    async fn run_remote_url_job(self: Arc<Self>, mut job: TransferJobRecord, max_bytes: u64) {
        let sem = self.upload_sem.read().await.clone();
        let _permit = sem.acquire_owned().await.ok();
        self.active_uploads.fetch_add(1, Ordering::Relaxed);
        let cancel = Arc::new(AtomicBool::new(false));
        self.cancel_flags
            .lock()
            .unwrap()
            .insert(job.id.clone(), Arc::clone(&cancel));

        let staging_path = self.staging_dir.join(format!("url_{}.part", job.id));
        let res = async {
            let url = job
                .remote_url
                .clone()
                .ok_or_else(|| anyhow!("missing remote_url"))?;
            job.state = "running".into();
            let _ = self.repo.upsert_transfer_job(&job);
            self.broadcast_snapshot();

            let (bytes, filename) = download_remote_url_resumable(
                &url,
                &staging_path,
                max_bytes,
                Arc::clone(&cancel),
                |done, total| {
                    job.bytes_done = done;
                    job.bytes_total = total;
                    let _ = self.repo.upsert_transfer_job(&job);
                    self.broadcast_snapshot();
                },
            )
            .await?;

            job.name = filename;
            job.bytes_total = bytes;
            job.local_path = Some(staging_path.to_string_lossy().to_string());
            self.execute_upload(&mut job, &cancel).await
        }
        .await;

        let _ = fs::remove_file(&staging_path);
        self.active_uploads.fetch_sub(1, Ordering::Relaxed);
        self.cancel_flags.lock().unwrap().remove(&job.id);

        if let Err(e) = res {
            job.state = if cancel.load(Ordering::Relaxed) {
                "cancelled".into()
            } else {
                "failed".into()
            };
            job.error_message = Some(e.to_string());
        } else {
            job.state = "completed".into();
            job.bytes_done = job.bytes_total;
        }
        let _ = self.repo.upsert_transfer_job(&job);
        self.broadcast_snapshot();
    }

    async fn run_download_job(self: Arc<Self>, mut job: TransferJobRecord) {
        let sem = self.download_sem.read().await.clone();
        let _permit = sem.acquire_owned().await.ok();
        self.active_downloads.fetch_add(1, Ordering::Relaxed);
        let cancel = Arc::new(AtomicBool::new(false));
        self.cancel_flags
            .lock()
            .unwrap()
            .insert(job.id.clone(), Arc::clone(&cancel));

        let res = self.execute_download(&mut job, &cancel).await;
        self.active_downloads.fetch_sub(1, Ordering::Relaxed);
        self.cancel_flags.lock().unwrap().remove(&job.id);

        if let Err(e) = res {
            job.state = if cancel.load(Ordering::Relaxed) {
                "cancelled".into()
            } else {
                "failed".into()
            };
            job.error_message = Some(e.to_string());
        } else {
            job.state = "completed".into();
            job.bytes_done = job.bytes_total;
        }
        let _ = self.repo.upsert_transfer_job(&job);
        self.broadcast_snapshot();
    }

    async fn execute_download(
        &self,
        job: &mut TransferJobRecord,
        cancel: &AtomicBool,
    ) -> Result<()> {
        let entry_id = job
            .entry_id
            .clone()
            .ok_or_else(|| anyhow!("missing entry_id"))?;
        let entry = self
            .repo
            .get_entry(&entry_id)?
            .ok_or_else(|| anyhow!("entry not found"))?;
        let final_dest = PathBuf::from(
            job.local_path
                .as_deref()
                .ok_or_else(|| anyhow!("missing local_path"))?,
        );

        job.state = "running".into();
        let _ = self.repo.upsert_transfer_job(job);
        self.broadcast_snapshot();

        if let Some(vault_id) = &entry.vault_id {
            let dek = {
                let guard = self.mtproto.unlocked_vault_deks.read().unwrap();
                guard
                    .get(vault_id)
                    .cloned()
                    .ok_or_else(|| anyhow!("vault {vault_id} is locked; unlock before downloading"))?
            };
            let enc_tmp = self.staging_dir.join(format!("dl_enc_{}.tvenc", job.id));
            {
                let mut f = File::create(&enc_tmp)?;
                let mut dl_written = 0u64;
                self.mtproto
                    .download_entry_chunks(&entry_id, |chunk| {
                        if cancel.load(Ordering::Relaxed) {
                            return Err(anyhow!("download cancelled"));
                        }
                        use std::io::Write;
                        f.write_all(chunk)?;
                        dl_written += chunk.len() as u64;
                        job.bytes_done = dl_written;
                        let _ = self.repo.upsert_transfer_job(job);
                        self.broadcast_snapshot();
                        Ok(())
                    })
                    .await?;
            }
            job.state = "verifying".into();
            let _ = self.repo.upsert_transfer_job(job);
            self.broadcast_snapshot();

            let safe_plain = sanitize_windows_filename(&entry.name);
            let tmp_plain = final_dest.with_file_name(format!("{safe_plain}.tv-dl-tmp"));
            let dec_res = (|| -> Result<()> {
                let r = BufReader::new(File::open(&enc_tmp)?);
                let w = BufWriter::new(File::create(&tmp_plain)?);
                let plain_len = decrypt_reader_to_writer(&dek, r, w)?;
                if plain_len != entry.size_bytes {
                    return Err(anyhow!(
                        "decrypted byte mismatch: got {plain_len}, expected {}",
                        entry.size_bytes
                    ));
                }
                if final_dest.exists() {
                    fs::remove_file(&final_dest)?;
                }
                fs::rename(&tmp_plain, &final_dest)?;
                Ok(())
            })();
            let _ = fs::remove_file(&enc_tmp);
            if dec_res.is_err() {
                let _ = fs::remove_file(&tmp_plain);
            }
            return dec_res;
        }

        let mut atomic_dl = AtomicTempDownloader::create(&final_dest)?;
        self.mtproto
            .download_entry_chunks(&entry_id, |chunk| {
                if cancel.load(Ordering::Relaxed) {
                    return Err(anyhow!("download cancelled"));
                }
                atomic_dl.write_chunk(chunk)?;
                job.bytes_done = atomic_dl.bytes_written();
                let _ = self.repo.upsert_transfer_job(job);
                self.broadcast_snapshot();
                Ok(())
            })
            .await?;

        job.state = "verifying".into();
        let _ = self.repo.upsert_transfer_job(job);
        self.broadcast_snapshot();

        atomic_dl.commit(entry.size_bytes, entry.sha256_hex.as_deref())?;
        Ok(())
    }

    pub fn broadcast_snapshot(&self) {
        if let Ok(jobs) = self.repo.list_transfer_jobs() {
            let _ = self.events_tx.send(TransferProgressEvent {
                jobs,
                active_uploads: self.active_uploads.load(Ordering::Relaxed),
                active_downloads: self.active_downloads.load(Ordering::Relaxed),
            });
        }
    }
}

fn cleanup_temps(paths: &[PathBuf]) {
    for p in paths {
        let _ = fs::remove_file(p);
    }
}

fn sanitize_windows_filename(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| match c {
            '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*' => '_',
            c if c.is_control() => '_',
            other => other,
        })
        .collect();
    let trimmed = cleaned.trim_end_matches(['.', ' ']);
    if trimmed.is_empty() {
        "televault_file.bin".to_string()
    } else {
        trimmed.to_string()
    }
}
