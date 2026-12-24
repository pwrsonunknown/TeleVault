use crate::crypto::argon2_aes::{decrypt_blob, encrypt_blob, random_bytes};
use crate::crypto::dpapi::{protect_for_current_user, unprotect_for_current_user};
use crate::sync::scanner::TreeNode;
use anyhow::{anyhow, Context, Result};
use chrono::Utc;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::Path;
use std::sync::{Arc, Mutex};
use zeroize::Zeroizing;

const DPAPI_MASTER_KEY_KV: &str = "__televault_dpapi_master_key_v1";
const DPAPI_ENTROPY: &[u8] = b"TeleVault.MasterKey.DPAPI.v1";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DriveRootRecord {
    pub id: String,
    pub root_kind: String,
    pub title: String,
    pub channel_id: Option<i64>,
    pub access_hash: Option<i64>,
    pub about: String,
    pub total_bytes: u64,
    pub item_count: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChunkPart {
    pub part_index: u32,
    pub msg_id: i32,
    pub size_bytes: u64,
    pub sha256_hex: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DriveEntryRecord {
    pub id: String,
    pub root_id: String,
    pub parent_id: Option<String>,
    pub name: String,
    pub is_dir: bool,
    pub size_bytes: u64,
    pub mime_type: String,
    pub sha256_hex: Option<String>,
    pub modified_unix: i64,
    pub created_unix: i64,
    pub vault_id: Option<String>,
    pub is_chunked: bool,
    pub chunk_count: u32,
    pub chunk_manifest_json: Option<String>,
    pub telegram_msg_id: Option<i32>,
    pub telegram_file_id: Option<String>,
    pub has_thumbnail: bool,
    pub is_starred: bool,
    pub trashed_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VaultKeyRecord {
    pub id: String,
    pub label: String,
    pub kdf_salt: Vec<u8>,
    pub wrapped_dek_nonce: Vec<u8>,
    pub wrapped_dek_ct: Vec<u8>,
    pub recovery_nonce: Vec<u8>,
    pub recovery_ct: Vec<u8>,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransferJobRecord {
    pub id: String,
    pub kind: String,
    pub root_id: String,
    pub parent_id: Option<String>,
    pub entry_id: Option<String>,
    pub local_path: Option<String>,
    pub remote_url: Option<String>,
    pub name: String,
    pub bytes_done: u64,
    pub bytes_total: u64,
    pub part_index: u32,
    pub part_total: u32,
    pub zip_if_folder: bool,
    pub chunk_over_2gb: bool,
    pub vault_id: Option<String>,
    pub state: String,
    pub error_message: Option<String>,
    pub retry_count: u32,
    pub next_retry_unix: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncMappingRecord {
    pub id: String,
    pub local_path: String,
    pub root_id: String,
    pub remote_folder_id: Option<String>,
    pub direction: String,
    pub last_synced_unix: Option<i64>,
}

/// Thread-safe local SQLite repository storing encrypted credentials,
/// virtual filesystem hierarchy, transfer queue, 3-way sync anchors, and thumbnails.
#[derive(Clone)]
pub struct DatabaseRepo {
    conn: Arc<Mutex<Connection>>,
    master_key: Arc<Mutex<Option<Zeroizing<[u8; 32]>>>>,
}

impl DatabaseRepo {
    pub fn open(db_path: &Path) -> Result<Self> {
        if let Some(parent) = db_path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let conn = Connection::open(db_path).context("failed to open TeleVault SQLite DB")?;
        conn.execute_batch(include_str!("schema.sql"))
            .context("failed to initialize TeleVault SQLite schema")?;

        let repo = Self {
            conn: Arc::new(Mutex::new(conn)),
            master_key: Arc::new(Mutex::new(None)),
        };
        repo.ensure_schema_migrations()?;
        repo.ensure_saved_messages_root()?;
        Ok(repo)
    }

    pub fn open_in_memory() -> Result<Self> {
        let conn = Connection::open_in_memory()?;
        conn.execute_batch(include_str!("schema.sql"))?;
        let repo = Self {
            conn: Arc::new(Mutex::new(conn)),
            master_key: Arc::new(Mutex::new(None)),
        };
        repo.ensure_schema_migrations()?;
        repo.ensure_saved_messages_root()?;
        Ok(repo)
    }

    fn ensure_schema_migrations(&self) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        // Add Google Drive columns (is_starred, trashed_at) to existing databases safely
        let mut stmt = conn.prepare("PRAGMA table_info(drive_entries)")?;
        let cols: Vec<String> = stmt
            .query_map([], |r| r.get::<_, String>(1))?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        drop(stmt);
        if !cols.iter().any(|c| c == "is_starred") {
            conn.execute(
                "ALTER TABLE drive_entries ADD COLUMN is_starred INTEGER NOT NULL DEFAULT 0",
                [],
            )?;
        }
        if !cols.iter().any(|c| c == "trashed_at") {
            conn.execute(
                "ALTER TABLE drive_entries ADD COLUMN trashed_at INTEGER",
                [],
            )?;
        }
        // Clean historical duplicate rows created because SQLite table UNIQUE(root_id, parent_id, name)
        // treated NULL parent_id values as distinct, and prevent future duplicates on re-index.
        conn.execute_batch(
            "DELETE FROM drive_entries
             WHERE telegram_msg_id IS NOT NULL
               AND rowid NOT IN (
                   SELECT MIN(rowid) FROM drive_entries
                   WHERE telegram_msg_id IS NOT NULL
                   GROUP BY root_id, telegram_msg_id
               );
             DELETE FROM drive_entries
             WHERE rowid NOT IN (
                 SELECT MIN(rowid) FROM drive_entries
                 GROUP BY root_id, COALESCE(parent_id, ''), name
             );
             CREATE UNIQUE INDEX IF NOT EXISTS idx_entries_unique_path
                 ON drive_entries(root_id, COALESCE(parent_id, ''), name);",
        )?;
        Ok(())
    }

    /// Initializes or unlocks the local AES-256-GCM master key protected by Windows DPAPI.
    pub fn unlock_with_dpapi(&self) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        let existing: Option<Vec<u8>> = conn
            .query_row(
                "SELECT ciphertext FROM secure_kv WHERE key = ?1",
                params![DPAPI_MASTER_KEY_KV],
                |r| r.get(0),
            )
            .optional()?;

        let dek = match existing {
            Some(blob) => {
                let raw = unprotect_for_current_user(&blob, DPAPI_ENTROPY)?;
                if raw.len() != 32 {
                    return Err(anyhow!("corrupt DPAPI master key length"));
                }
                let mut key = Zeroizing::new([0u8; 32]);
                key.copy_from_slice(&raw);
                key
            }
            None => {
                let key = Zeroizing::new(random_bytes::<32>());
                let dpapi_blob = protect_for_current_user(key.as_ref(), DPAPI_ENTROPY)?;
                let now = Utc::now().timestamp();
                conn.execute(
                    "INSERT INTO secure_kv(key, nonce, ciphertext, updated_at) VALUES (?1, ?2, ?3, ?4)",
                    params![DPAPI_MASTER_KEY_KV, b"DPAPI".as_slice(), dpapi_blob, now],
                )?;
                key
            }
        };

        *self.master_key.lock().unwrap() = Some(dek);
        Ok(())
    }

    pub fn is_unlocked(&self) -> bool {
        self.master_key.lock().unwrap().is_some()
    }

    pub fn lock(&self) {
        *self.master_key.lock().unwrap() = None;
    }

    fn require_master_key(&self) -> Result<Zeroizing<[u8; 32]>> {
        self.master_key
            .lock()
            .unwrap()
            .clone()
            .ok_or_else(|| anyhow!("local encrypted store is locked"))
    }

    pub fn set_secret(&self, key: &str, plaintext: &[u8]) -> Result<()> {
        let mk = self.require_master_key()?;
        let (nonce, ct) = encrypt_blob(&mk, plaintext, key.as_bytes())?;
        let now = Utc::now().timestamp();
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO secure_kv(key, nonce, ciphertext, updated_at)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(key) DO UPDATE SET nonce = excluded.nonce, ciphertext = excluded.ciphertext, updated_at = excluded.updated_at",
            params![key, nonce.as_slice(), ct, now],
        )?;
        Ok(())
    }

    pub fn get_secret(&self, key: &str) -> Result<Option<Zeroizing<Vec<u8>>>> {
        let mk = self.require_master_key()?;
        let conn = self.conn.lock().unwrap();
        let row: Option<(Vec<u8>, Vec<u8>)> = conn
            .query_row(
                "SELECT nonce, ciphertext FROM secure_kv WHERE key = ?1",
                params![key],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        match row {
            Some((nonce, ct)) => {
                let pt = decrypt_blob(&mk, &nonce, &ct, key.as_bytes())?;
                Ok(Some(Zeroizing::new(pt)))
            }
            None => Ok(None),
        }
    }

    pub fn delete_secret(&self, key: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute("DELETE FROM secure_kv WHERE key = ?1", params![key])?;
        Ok(())
    }

    fn ensure_saved_messages_root(&self) -> Result<()> {
        let now = Utc::now().timestamp();
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT OR IGNORE INTO drive_roots(id, root_kind, title, channel_id, access_hash, about, total_bytes, item_count, created_at, updated_at)
             VALUES ('saved_messages', 'saved_messages', 'Saved Messages', NULL, NULL, 'Personal Telegram Cloud Root', 0, 0, ?1, ?1)",
            params![now],
        )?;
        Ok(())
    }

    pub fn upsert_channel_root(
        &self,
        channel_id: i64,
        access_hash: Option<i64>,
        title: &str,
        about: &str,
    ) -> Result<DriveRootRecord> {
        let id = format!("channel_{channel_id}");
        let now = Utc::now().timestamp();
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO drive_roots(id, root_kind, title, channel_id, access_hash, about, total_bytes, item_count, created_at, updated_at)
             VALUES (?1, 'channel', ?2, ?3, ?4, ?5, 0, 0, ?6, ?6)
             ON CONFLICT(id) DO UPDATE SET title = excluded.title, access_hash = excluded.access_hash, about = excluded.about, updated_at = excluded.updated_at",
            params![id, title, channel_id, access_hash, about, now],
        )?;
        drop(conn);
        self.get_root(&id)?
            .ok_or_else(|| anyhow!("failed to read inserted channel root"))
    }

    pub fn get_root(&self, root_id: &str) -> Result<Option<DriveRootRecord>> {
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT r.id, r.root_kind, r.title, r.channel_id, r.access_hash, r.about,
                    COALESCE((SELECT SUM(e.size_bytes) FROM drive_entries e WHERE e.root_id = r.id AND e.is_dir = 0 AND e.trashed_at IS NULL), 0),
                    COALESCE((SELECT COUNT(*) FROM drive_entries e WHERE e.root_id = r.id AND e.trashed_at IS NULL), 0)
             FROM drive_roots r WHERE r.id = ?1",
            params![root_id],
            |r| {
                Ok(DriveRootRecord {
                    id: r.get(0)?,
                    root_kind: r.get(1)?,
                    title: r.get(2)?,
                    channel_id: r.get(3)?,
                    access_hash: r.get(4)?,
                    about: r.get(5)?,
                    total_bytes: r.get::<_, i64>(6)? as u64,
                    item_count: r.get::<_, i64>(7)? as u64,
                })
            },
        )
        .optional()
        .map_err(Into::into)
    }

    pub fn list_roots(&self) -> Result<Vec<DriveRootRecord>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT r.id, r.root_kind, r.title, r.channel_id, r.access_hash, r.about,
                    COALESCE((SELECT SUM(e.size_bytes) FROM drive_entries e WHERE e.root_id = r.id AND e.is_dir = 0 AND e.trashed_at IS NULL), 0),
                    COALESCE((SELECT COUNT(*) FROM drive_entries e WHERE e.root_id = r.id AND e.trashed_at IS NULL), 0)
             FROM drive_roots r
             ORDER BY CASE WHEN r.root_kind = 'saved_messages' THEN 0 ELSE 1 END, r.title ASC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(DriveRootRecord {
                id: r.get(0)?,
                root_kind: r.get(1)?,
                title: r.get(2)?,
                channel_id: r.get(3)?,
                access_hash: r.get(4)?,
                about: r.get(5)?,
                total_bytes: r.get::<_, i64>(6)? as u64,
                item_count: r.get::<_, i64>(7)? as u64,
            })
        })?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Into::into)
    }

    pub fn insert_entry(&self, entry: &DriveEntryRecord) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        if let Some(msg_id) = entry.telegram_msg_id {
            let existing_by_msg: Option<String> = conn
                .query_row(
                    "SELECT id FROM drive_entries WHERE root_id = ?1 AND telegram_msg_id = ?2 LIMIT 1",
                    params![entry.root_id, msg_id],
                    |r| r.get(0),
                )
                .optional()?;
            if let Some(existing_id) = existing_by_msg {
                conn.execute(
                    "UPDATE drive_entries SET
                        size_bytes = ?1,
                        mime_type = ?2,
                        sha256_hex = COALESCE(?3, sha256_hex),
                        modified_unix = ?4,
                        vault_id = COALESCE(?5, vault_id),
                        is_chunked = ?6,
                        chunk_count = ?7,
                        chunk_manifest_json = COALESCE(?8, chunk_manifest_json),
                        telegram_file_id = COALESCE(?9, telegram_file_id),
                        has_thumbnail = CASE WHEN has_thumbnail = 1 THEN 1 ELSE ?10 END
                     WHERE id = ?11",
                    params![
                        entry.size_bytes as i64,
                        entry.mime_type,
                        entry.sha256_hex,
                        entry.modified_unix,
                        entry.vault_id,
                        entry.is_chunked as i32,
                        entry.chunk_count as i64,
                        entry.chunk_manifest_json,
                        entry.telegram_file_id,
                        entry.has_thumbnail as i32,
                        existing_id,
                    ],
                )?;
                return Ok(());
            }
        }

        let existing_by_path: Option<String> = conn
            .query_row(
                "SELECT id FROM drive_entries WHERE root_id = ?1 AND parent_id IS ?2 AND name = ?3 LIMIT 1",
                params![entry.root_id, entry.parent_id, entry.name],
                |r| r.get(0),
            )
            .optional()?;

        if let Some(existing_id) = existing_by_path {
            conn.execute(
                "UPDATE drive_entries SET
                    is_dir = ?1,
                    size_bytes = ?2,
                    mime_type = ?3,
                    sha256_hex = ?4,
                    modified_unix = ?5,
                    vault_id = ?6,
                    is_chunked = ?7,
                    chunk_count = ?8,
                    chunk_manifest_json = ?9,
                    telegram_msg_id = ?10,
                    telegram_file_id = ?11,
                    has_thumbnail = ?12
                 WHERE id = ?13",
                params![
                    entry.is_dir as i32,
                    entry.size_bytes as i64,
                    entry.mime_type,
                    entry.sha256_hex,
                    entry.modified_unix,
                    entry.vault_id,
                    entry.is_chunked as i32,
                    entry.chunk_count as i64,
                    entry.chunk_manifest_json,
                    entry.telegram_msg_id,
                    entry.telegram_file_id,
                    entry.has_thumbnail as i32,
                    existing_id,
                ],
            )?;
            return Ok(());
        }

        conn.execute(
            "INSERT INTO drive_entries(
                id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                is_starred, trashed_at
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19)",
            params![
                entry.id,
                entry.root_id,
                entry.parent_id,
                entry.name,
                entry.is_dir as i32,
                entry.size_bytes as i64,
                entry.mime_type,
                entry.sha256_hex,
                entry.modified_unix,
                entry.created_unix,
                entry.vault_id,
                entry.is_chunked as i32,
                entry.chunk_count as i64,
                entry.chunk_manifest_json,
                entry.telegram_msg_id,
                entry.telegram_file_id,
                entry.has_thumbnail as i32,
                entry.is_starred as i32,
                entry.trashed_at,
            ],
        )?;
        Ok(())
    }

    pub fn get_entry(&self, entry_id: &str) -> Result<Option<DriveEntryRecord>> {
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                    modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                    chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                    is_starred, trashed_at
             FROM drive_entries WHERE id = ?1",
            params![entry_id],
            row_to_entry,
        )
        .optional()
        .map_err(Into::into)
    }

    pub fn list_folder_paged(
        &self,
        root_id: &str,
        parent_id: Option<&str>,
        offset: u32,
        limit: u32,
        query: Option<&str>,
    ) -> Result<(u64, Vec<DriveEntryRecord>)> {
        let conn = self.conn.lock().unwrap();
        let like_pattern = query
            .map(|q| q.trim())
            .filter(|q| !q.is_empty())
            .map(|q| format!("%{}%", q.to_lowercase()));

        let total: i64 = match (&parent_id, &like_pattern) {
            (Some(pid), Some(pat)) => conn.query_row(
                "SELECT COUNT(*) FROM drive_entries WHERE root_id = ?1 AND parent_id = ?2 AND trashed_at IS NULL AND LOWER(name) LIKE ?3",
                params![root_id, pid, pat],
                |r| r.get(0),
            )?,
            (Some(pid), None) => conn.query_row(
                "SELECT COUNT(*) FROM drive_entries WHERE root_id = ?1 AND parent_id = ?2 AND trashed_at IS NULL",
                params![root_id, pid],
                |r| r.get(0),
            )?,
            (None, Some(pat)) => conn.query_row(
                "SELECT COUNT(*) FROM drive_entries WHERE root_id = ?1 AND parent_id IS NULL AND trashed_at IS NULL AND LOWER(name) LIKE ?2",
                params![root_id, pat],
                |r| r.get(0),
            )?,
            (None, None) => conn.query_row(
                "SELECT COUNT(*) FROM drive_entries WHERE root_id = ?1 AND parent_id IS NULL AND trashed_at IS NULL",
                params![root_id],
                |r| r.get(0),
            )?,
        };

        let items = match (&parent_id, &like_pattern) {
            (Some(pid), Some(pat)) => {
                let mut stmt = conn.prepare(
                    "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                            modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                            chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                            is_starred, trashed_at
                     FROM drive_entries
                     WHERE root_id = ?1 AND parent_id = ?2 AND trashed_at IS NULL AND LOWER(name) LIKE ?3
                     ORDER BY is_dir DESC, name ASC LIMIT ?4 OFFSET ?5",
                )?;
                let rows = stmt
                    .query_map(params![root_id, pid, pat, limit as i64, offset as i64], row_to_entry)?
                    .collect::<std::result::Result<Vec<_>, _>>()?;
                rows
            }
            (Some(pid), None) => {
                let mut stmt = conn.prepare(
                    "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                            modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                            chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                            is_starred, trashed_at
                     FROM drive_entries
                     WHERE root_id = ?1 AND parent_id = ?2 AND trashed_at IS NULL
                     ORDER BY is_dir DESC, name ASC LIMIT ?3 OFFSET ?4",
                )?;
                let rows = stmt
                    .query_map(params![root_id, pid, limit as i64, offset as i64], row_to_entry)?
                    .collect::<std::result::Result<Vec<_>, _>>()?;
                rows
            }
            (None, Some(pat)) => {
                let mut stmt = conn.prepare(
                    "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                            modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                            chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                            is_starred, trashed_at
                     FROM drive_entries
                     WHERE root_id = ?1 AND parent_id IS NULL AND trashed_at IS NULL AND LOWER(name) LIKE ?2
                     ORDER BY is_dir DESC, name ASC LIMIT ?3 OFFSET ?4",
                )?;
                let rows = stmt
                    .query_map(params![root_id, pat, limit as i64, offset as i64], row_to_entry)?
                    .collect::<std::result::Result<Vec<_>, _>>()?;
                rows
            }
            (None, None) => {
                let mut stmt = conn.prepare(
                    "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                            modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                            chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                            is_starred, trashed_at
                     FROM drive_entries
                     WHERE root_id = ?1 AND parent_id IS NULL AND trashed_at IS NULL
                     ORDER BY is_dir DESC, name ASC LIMIT ?2 OFFSET ?3",
                )?;
                let rows = stmt
                    .query_map(params![root_id, limit as i64, offset as i64], row_to_entry)?
                    .collect::<std::result::Result<Vec<_>, _>>()?;
                rows
            }
        };

        Ok((total as u64, items))
    }

    pub fn resolve_entry_by_path(&self, root_id: &str, rel_path: &str) -> Result<Option<DriveEntryRecord>> {
        let trimmed = rel_path.trim_matches('/');
        if trimmed.is_empty() {
            return Ok(None);
        }
        let mut current_parent: Option<String> = None;
        let mut current_entry: Option<DriveEntryRecord> = None;
        for segment in trimmed.split('/') {
            let conn = self.conn.lock().unwrap();
            let found = match &current_parent {
                Some(pid) => conn
                    .query_row(
                        "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                                modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                                chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                                is_starred, trashed_at
                         FROM drive_entries WHERE root_id = ?1 AND parent_id = ?2 AND name = ?3 AND trashed_at IS NULL",
                        params![root_id, pid, segment],
                        row_to_entry,
                    )
                    .optional()?,
                None => conn
                    .query_row(
                        "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                                modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                                chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                                is_starred, trashed_at
                         FROM drive_entries WHERE root_id = ?1 AND parent_id IS NULL AND name = ?2 AND trashed_at IS NULL",
                        params![root_id, segment],
                        row_to_entry,
                    )
                    .optional()?,
            };
            match found {
                Some(e) => {
                    current_parent = Some(e.id.clone());
                    current_entry = Some(e);
                }
                None => return Ok(None),
            }
        }
        Ok(current_entry)
    }

    pub fn rename_entry(&self, entry_id: &str, new_name: &str) -> Result<()> {
        let now = Utc::now().timestamp();
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "UPDATE drive_entries SET name = ?1, modified_unix = ?2 WHERE id = ?3",
            params![new_name, now, entry_id],
        )?;
        Ok(())
    }

    pub fn move_entry(
        &self,
        entry_id: &str,
        target_root_id: &str,
        target_parent_id: Option<&str>,
    ) -> Result<()> {
        let now = Utc::now().timestamp();
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "UPDATE drive_entries SET root_id = ?1, parent_id = ?2, modified_unix = ?3 WHERE id = ?4",
            params![target_root_id, target_parent_id, now, entry_id],
        )?;
        Ok(())
    }

    pub fn delete_entry(&self, entry_id: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "DELETE FROM transfer_jobs WHERE entry_id = ?1 AND state NOT IN ('running', 'verifying')",
            params![entry_id],
        )?;
        conn.execute("DELETE FROM drive_entries WHERE id = ?1", params![entry_id])?;
        Ok(())
    }

    pub fn collect_tree_msg_ids(&self, root_entry_ids: &[String]) -> Result<BTreeMap<String, Vec<i32>>> {
        let mut by_root: BTreeMap<String, Vec<i32>> = BTreeMap::new();
        let mut queue: Vec<String> = root_entry_ids.to_vec();
        let mut visited = std::collections::HashSet::new();
        let conn = self.conn.lock().unwrap();

        while let Some(eid) = queue.pop() {
            if !visited.insert(eid.clone()) {
                continue;
            }
            let entry: Option<DriveEntryRecord> = conn
                .query_row(
                    "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                            modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                            chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                            is_starred, trashed_at
                     FROM drive_entries WHERE id = ?1",
                    params![eid],
                    row_to_entry,
                )
                .optional()?;
            let Some(rec) = entry else { continue };
            if rec.is_dir {
                let mut stmt = conn.prepare("SELECT id FROM drive_entries WHERE parent_id = ?1")?;
                let children = stmt
                    .query_map(params![rec.id], |r| r.get::<_, String>(0))?
                    .collect::<std::result::Result<Vec<_>, _>>()?;
                queue.extend(children);
            } else {
                let bucket = by_root.entry(rec.root_id.clone()).or_default();
                if let Some(mid) = rec.telegram_msg_id {
                    bucket.push(mid);
                }
                if rec.is_chunked {
                    if let Some(json) = rec.chunk_manifest_json.as_deref() {
                        if let Ok(parts) = serde_json::from_str::<Vec<ChunkPart>>(json) {
                            for p in parts {
                                bucket.push(p.msg_id);
                            }
                        }
                    }
                }
            }
        }
        Ok(by_root)
    }

    pub fn clear_root_entries(&self, root_id: &str, clear_transfers: bool) -> Result<u64> {
        let mut conn = self.conn.lock().unwrap();
        let tx = conn.transaction()?;
        let deleted = tx.execute("DELETE FROM drive_entries WHERE root_id = ?1", params![root_id])? as u64;
        if clear_transfers {
            tx.execute("DELETE FROM transfer_jobs WHERE root_id = ?1", params![root_id])?;
        }
        tx.execute(
            "UPDATE drive_roots SET total_bytes = 0, item_count = 0, updated_at = ?2 WHERE id = ?1",
            params![root_id, Utc::now().timestamp()],
        )?;
        tx.commit()?;
        Ok(deleted)
    }

    pub fn remove_root(&self, root_id: &str) -> Result<()> {
        if root_id == "saved_messages" {
            self.clear_root_entries(root_id, true)?;
            return Ok(());
        }
        let mut conn = self.conn.lock().unwrap();
        let tx = conn.transaction()?;
        tx.execute("DELETE FROM transfer_jobs WHERE root_id = ?1", params![root_id])?;
        tx.execute("DELETE FROM drive_entries WHERE root_id = ?1", params![root_id])?;
        tx.execute("DELETE FROM drive_roots WHERE id = ?1", params![root_id])?;
        tx.commit()?;
        Ok(())
    }

    pub fn reset_account_data(&self) -> Result<()> {
        let mut conn = self.conn.lock().unwrap();
        let tx = conn.transaction()?;
        tx.execute("DELETE FROM encrypted_thumbnails", [])?;
        tx.execute("DELETE FROM sync_tree_snapshots", [])?;
        tx.execute("DELETE FROM sync_mappings", [])?;
        tx.execute("DELETE FROM transfer_jobs", [])?;
        tx.execute("DELETE FROM drive_entries", [])?;
        tx.execute("DELETE FROM drive_roots WHERE id != 'saved_messages'", [])?;
        tx.execute(
            "UPDATE drive_roots SET total_bytes = 0, item_count = 0, updated_at = ?1 WHERE id = 'saved_messages'",
            params![Utc::now().timestamp()],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn save_vault_key(&self, rec: &VaultKeyRecord) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO vault_keys(id, label, kdf_salt, wrapped_dek_nonce, wrapped_dek_ct, recovery_nonce, recovery_ct, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            params![
                rec.id,
                rec.label,
                rec.kdf_salt,
                rec.wrapped_dek_nonce,
                rec.wrapped_dek_ct,
                rec.recovery_nonce,
                rec.recovery_ct,
                rec.created_at
            ],
        )?;
        Ok(())
    }

    pub fn get_vault_key(&self, vault_id: &str) -> Result<Option<VaultKeyRecord>> {
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT id, label, kdf_salt, wrapped_dek_nonce, wrapped_dek_ct, recovery_nonce, recovery_ct, created_at
             FROM vault_keys WHERE id = ?1",
            params![vault_id],
            |r| {
                Ok(VaultKeyRecord {
                    id: r.get(0)?,
                    label: r.get(1)?,
                    kdf_salt: r.get(2)?,
                    wrapped_dek_nonce: r.get(3)?,
                    wrapped_dek_ct: r.get(4)?,
                    recovery_nonce: r.get(5)?,
                    recovery_ct: r.get(6)?,
                    created_at: r.get(7)?,
                })
            },
        )
        .optional()
        .map_err(Into::into)
    }

    pub fn list_vault_keys(&self) -> Result<Vec<VaultKeyRecord>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, label, kdf_salt, wrapped_dek_nonce, wrapped_dek_ct, recovery_nonce, recovery_ct, created_at
             FROM vault_keys ORDER BY created_at DESC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(VaultKeyRecord {
                id: r.get(0)?,
                label: r.get(1)?,
                kdf_salt: r.get(2)?,
                wrapped_dek_nonce: r.get(3)?,
                wrapped_dek_ct: r.get(4)?,
                recovery_nonce: r.get(5)?,
                recovery_ct: r.get(6)?,
                created_at: r.get(7)?,
            })
        })?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Into::into)
    }

    pub fn set_entry_vault(&self, entry_id: &str, vault_id: Option<&str>) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "UPDATE drive_entries SET vault_id = ?1 WHERE id = ?2",
            params![vault_id, entry_id],
        )?;
        Ok(())
    }

    pub fn save_encrypted_thumbnail(&self, entry_id: &str, png_or_webp: &[u8]) -> Result<()> {
        let mk = self.require_master_key()?;
        let (nonce, ct) = encrypt_blob(&mk, png_or_webp, entry_id.as_bytes())?;
        let now = Utc::now().timestamp();
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO encrypted_thumbnails(entry_id, nonce, ciphertext, updated_at)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(entry_id) DO UPDATE SET nonce = excluded.nonce, ciphertext = excluded.ciphertext, updated_at = excluded.updated_at",
            params![entry_id, nonce.as_slice(), ct, now],
        )?;
        conn.execute(
            "UPDATE drive_entries SET has_thumbnail = 1 WHERE id = ?1",
            params![entry_id],
        )?;
        Ok(())
    }

    pub fn load_decrypted_thumbnail(&self, entry_id: &str) -> Result<Option<Vec<u8>>> {
        let mk = self.require_master_key()?;
        let conn = self.conn.lock().unwrap();
        let row: Option<(Vec<u8>, Vec<u8>)> = conn
            .query_row(
                "SELECT nonce, ciphertext FROM encrypted_thumbnails WHERE entry_id = ?1",
                params![entry_id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        match row {
            Some((nonce, ct)) => Ok(Some(decrypt_blob(&mk, &nonce, &ct, entry_id.as_bytes())?)),
            None => Ok(None),
        }
    }

    pub fn upsert_transfer_job(&self, job: &TransferJobRecord) -> Result<()> {
        let now = Utc::now().timestamp();
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO transfer_jobs(
                id, kind, root_id, parent_id, entry_id, local_path, remote_url, name,
                bytes_done, bytes_total, part_index, part_total, zip_if_folder, chunk_over_2gb,
                vault_id, state, error_message, retry_count, next_retry_unix, created_at, updated_at
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?20)
            ON CONFLICT(id) DO UPDATE SET
                bytes_done = excluded.bytes_done,
                bytes_total = excluded.bytes_total,
                part_index = excluded.part_index,
                part_total = excluded.part_total,
                state = excluded.state,
                error_message = excluded.error_message,
                retry_count = excluded.retry_count,
                next_retry_unix = excluded.next_retry_unix,
                updated_at = excluded.updated_at",
            params![
                job.id,
                job.kind,
                job.root_id,
                job.parent_id,
                job.entry_id,
                job.local_path,
                job.remote_url,
                job.name,
                job.bytes_done as i64,
                job.bytes_total as i64,
                job.part_index as i64,
                job.part_total as i64,
                job.zip_if_folder as i32,
                job.chunk_over_2gb as i32,
                job.vault_id,
                job.state,
                job.error_message,
                job.retry_count as i64,
                job.next_retry_unix,
                now,
            ],
        )?;
        Ok(())
    }

    pub fn list_transfer_jobs(&self) -> Result<Vec<TransferJobRecord>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, kind, root_id, parent_id, entry_id, local_path, remote_url, name,
                    bytes_done, bytes_total, part_index, part_total, zip_if_folder, chunk_over_2gb,
                    vault_id, state, error_message, retry_count, next_retry_unix
             FROM transfer_jobs ORDER BY created_at DESC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(TransferJobRecord {
                id: r.get(0)?,
                kind: r.get(1)?,
                root_id: r.get(2)?,
                parent_id: r.get(3)?,
                entry_id: r.get(4)?,
                local_path: r.get(5)?,
                remote_url: r.get(6)?,
                name: r.get(7)?,
                bytes_done: r.get::<_, i64>(8)? as u64,
                bytes_total: r.get::<_, i64>(9)? as u64,
                part_index: r.get::<_, i64>(10)? as u32,
                part_total: r.get::<_, i64>(11)? as u32,
                zip_if_folder: r.get::<_, i32>(12)? != 0,
                chunk_over_2gb: r.get::<_, i32>(13)? != 0,
                vault_id: r.get(14)?,
                state: r.get(15)?,
                error_message: r.get(16)?,
                retry_count: r.get::<_, i64>(17)? as u32,
                next_retry_unix: r.get(18)?,
            })
        })?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Into::into)
    }

    pub fn insert_sync_mapping(&self, mapping: &SyncMappingRecord) -> Result<()> {
        let now = Utc::now().timestamp();
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO sync_mappings(id, local_path, root_id, remote_folder_id, direction, last_synced_unix, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![
                mapping.id,
                mapping.local_path,
                mapping.root_id,
                mapping.remote_folder_id,
                mapping.direction,
                mapping.last_synced_unix,
                now,
            ],
        )?;
        Ok(())
    }

    pub fn list_sync_mappings(&self) -> Result<Vec<SyncMappingRecord>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, local_path, root_id, remote_folder_id, direction, last_synced_unix
             FROM sync_mappings ORDER BY created_at ASC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(SyncMappingRecord {
                id: r.get(0)?,
                local_path: r.get(1)?,
                root_id: r.get(2)?,
                remote_folder_id: r.get(3)?,
                direction: r.get(4)?,
                last_synced_unix: r.get(5)?,
            })
        })?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Into::into)
    }

    pub fn get_sync_mapping(&self, mapping_id: &str) -> Result<Option<SyncMappingRecord>> {
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT id, local_path, root_id, remote_folder_id, direction, last_synced_unix
             FROM sync_mappings WHERE id = ?1",
            params![mapping_id],
            |r| {
                Ok(SyncMappingRecord {
                    id: r.get(0)?,
                    local_path: r.get(1)?,
                    root_id: r.get(2)?,
                    remote_folder_id: r.get(3)?,
                    direction: r.get(4)?,
                    last_synced_unix: r.get(5)?,
                })
            },
        )
        .optional()
        .map_err(Into::into)
    }

    pub fn load_synced_tree(&self, mapping_id: &str) -> Result<BTreeMap<String, TreeNode>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT rel_path, is_dir, size_bytes, mtime_unix, sha256_hex, remote_entry_id
             FROM sync_tree_snapshots WHERE mapping_id = ?1",
        )?;
        let rows = stmt.query_map(params![mapping_id], |r| {
            let rel: String = r.get(0)?;
            Ok((
                rel.clone(),
                TreeNode {
                    rel_path: rel,
                    is_dir: r.get::<_, i32>(1)? != 0,
                    size_bytes: r.get::<_, i64>(2)? as u64,
                    mtime_unix: r.get(3)?,
                    sha256_hex: r.get(4)?,
                    remote_entry_id: r.get(5)?,
                },
            ))
        })?;
        let mut map = BTreeMap::new();
        for item in rows {
            let (k, v) = item?;
            map.insert(k, v);
        }
        Ok(map)
    }

    pub fn save_synced_tree(
        &self,
        mapping_id: &str,
        tree: &BTreeMap<String, TreeNode>,
    ) -> Result<()> {
        let now = Utc::now().timestamp();
        let mut conn = self.conn.lock().unwrap();
        let tx = conn.transaction()?;
        tx.execute(
            "DELETE FROM sync_tree_snapshots WHERE mapping_id = ?1",
            params![mapping_id],
        )?;
        {
            let mut stmt = tx.prepare(
                "INSERT INTO sync_tree_snapshots(mapping_id, rel_path, is_dir, size_bytes, mtime_unix, sha256_hex, remote_entry_id)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            )?;
            for node in tree.values() {
                stmt.execute(params![
                    mapping_id,
                    node.rel_path,
                    node.is_dir as i32,
                    node.size_bytes as i64,
                    node.mtime_unix,
                    node.sha256_hex,
                    node.remote_entry_id,
                ])?;
            }
        }
        tx.execute(
            "UPDATE sync_mappings SET last_synced_unix = ?1 WHERE id = ?2",
            params![now, mapping_id],
        )?;
        tx.commit()?;
        Ok(())
    }

    /// Builds a relative-path TreeNode map from the virtual remote hierarchy under a root/folder.
    pub fn build_remote_tree(
        &self,
        root_id: &str,
        base_folder_id: Option<&str>,
    ) -> Result<BTreeMap<String, TreeNode>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, parent_id, name, is_dir, size_bytes, modified_unix, sha256_hex
             FROM drive_entries WHERE root_id = ?1",
        )?;
        struct RawRow {
            id: String,
            parent_id: Option<String>,
            name: String,
            is_dir: bool,
            size_bytes: u64,
            modified_unix: i64,
            sha256_hex: Option<String>,
        }
        let rows = stmt
            .query_map(params![root_id], |r| {
                Ok(RawRow {
                    id: r.get(0)?,
                    parent_id: r.get(1)?,
                    name: r.get(2)?,
                    is_dir: r.get::<_, i32>(3)? != 0,
                    size_bytes: r.get::<_, i64>(4)? as u64,
                    modified_unix: r.get(5)?,
                    sha256_hex: r.get(6)?,
                })
            })?
            .collect::<std::result::Result<Vec<_>, _>>()?;

        let mut by_parent: BTreeMap<Option<String>, Vec<RawRow>> = BTreeMap::new();
        for row in rows {
            by_parent.entry(row.parent_id.clone()).or_default().push(row);
        }

        let mut out = BTreeMap::new();
        let mut stack: Vec<(Option<String>, String)> =
            vec![(base_folder_id.map(ToString::to_string), String::new())];

        while let Some((pid, prefix)) = stack.pop() {
            if let Some(children) = by_parent.get(&pid) {
                for c in children {
                    let rel = if prefix.is_empty() {
                        c.name.clone()
                    } else {
                        format!("{prefix}/{}", c.name)
                    };
                    out.insert(
                        rel.clone(),
                        TreeNode {
                            rel_path: rel.clone(),
                            is_dir: c.is_dir,
                            size_bytes: c.size_bytes,
                            mtime_unix: c.modified_unix,
                            sha256_hex: c.sha256_hex.clone(),
                            remote_entry_id: Some(c.id.clone()),
                        },
                    );
                    if c.is_dir {
                        stack.push((Some(c.id.clone()), rel));
                    }
                }
            }
        }
        Ok(out)
    }

    /// Ensures a virtual folder exists at `(root_id, parent_id, name)` and returns it.
    pub fn ensure_virtual_folder(
        &self,
        root_id: &str,
        parent_id: Option<&str>,
        name: &str,
    ) -> Result<DriveEntryRecord> {
        let conn = self.conn.lock().unwrap();
        let existing: Option<DriveEntryRecord> = conn
            .query_row(
                "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                        modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                        chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                        is_starred, trashed_at
                 FROM drive_entries
                 WHERE root_id = ?1 AND parent_id IS ?2 AND name = ?3 AND is_dir = 1 AND trashed_at IS NULL
                 LIMIT 1",
                params![root_id, parent_id, name],
                row_to_entry,
            )
            .optional()?;
        if let Some(found) = existing {
            return Ok(found);
        }
        drop(conn);

        let now = Utc::now().timestamp();
        let rec = DriveEntryRecord {
            id: uuid::Uuid::new_v4().to_string(),
            root_id: root_id.to_string(),
            parent_id: parent_id.map(ToString::to_string),
            name: name.to_string(),
            is_dir: true,
            size_bytes: 0,
            mime_type: "inode/directory".into(),
            sha256_hex: None,
            modified_unix: now,
            created_unix: now,
            vault_id: None,
            is_chunked: false,
            chunk_count: 1,
            chunk_manifest_json: None,
            telegram_msg_id: None,
            telegram_file_id: None,
            has_thumbnail: false,
            is_starred: false,
            trashed_at: None,
        };
        self.insert_entry(&rec)?;
        Ok(rec)
    }

    pub fn set_entry_starred(&self, entry_id: &str, starred: bool) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "UPDATE drive_entries SET is_starred = ?1 WHERE id = ?2",
            params![starred as i32, entry_id],
        )?;
        Ok(())
    }

    fn collect_descendant_ids(conn: &Connection, roots: &[String]) -> Result<Vec<String>> {
        let mut all = Vec::new();
        let mut queue = roots.to_vec();
        let mut seen = std::collections::HashSet::new();
        while let Some(id) = queue.pop() {
            if !seen.insert(id.clone()) {
                continue;
            }
            all.push(id.clone());
            let mut stmt = conn.prepare("SELECT id FROM drive_entries WHERE parent_id = ?1")?;
            let kids = stmt
                .query_map(params![id], |r| r.get::<_, String>(0))?
                .collect::<std::result::Result<Vec<_>, _>>()?;
            queue.extend(kids);
        }
        Ok(all)
    }

    pub fn trash_entries(&self, entry_ids: &[String]) -> Result<()> {
        let now = Utc::now().timestamp();
        let mut conn = self.conn.lock().unwrap();
        let all_ids = Self::collect_descendant_ids(&conn, entry_ids)?;
        let tx = conn.transaction()?;
        for id in &all_ids {
            tx.execute(
                "UPDATE drive_entries SET trashed_at = COALESCE(trashed_at, ?1) WHERE id = ?2",
                params![now, id],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    pub fn restore_entries(&self, entry_ids: &[String]) -> Result<()> {
        let mut conn = self.conn.lock().unwrap();
        let all_ids = Self::collect_descendant_ids(&conn, entry_ids)?;
        let tx = conn.transaction()?;
        for id in &all_ids {
            tx.execute(
                "UPDATE drive_entries SET trashed_at = NULL WHERE id = ?1",
                params![id],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    pub fn list_starred(&self) -> Result<Vec<DriveEntryRecord>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                    modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                    chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                    is_starred, trashed_at
             FROM drive_entries
             WHERE is_starred = 1 AND trashed_at IS NULL
             ORDER BY is_dir DESC, name ASC LIMIT 500",
        )?;
        let rows = stmt
            .query_map([], row_to_entry)?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        Ok(rows)
    }

    pub fn list_recent(&self, limit: u32) -> Result<Vec<DriveEntryRecord>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                    modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                    chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                    is_starred, trashed_at
             FROM drive_entries
             WHERE is_dir = 0 AND trashed_at IS NULL
             ORDER BY modified_unix DESC LIMIT ?1",
        )?;
        let rows = stmt
            .query_map(params![limit as i64], row_to_entry)?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        Ok(rows)
    }

    pub fn list_bin(&self) -> Result<Vec<DriveEntryRecord>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT d.id, d.root_id, d.parent_id, d.name, d.is_dir, d.size_bytes, d.mime_type, d.sha256_hex,
                    d.modified_unix, d.created_unix, d.vault_id, d.is_chunked, d.chunk_count,
                    d.chunk_manifest_json, d.telegram_msg_id, d.telegram_file_id, d.has_thumbnail,
                    d.is_starred, d.trashed_at
             FROM drive_entries d
             LEFT JOIN drive_entries p ON d.parent_id = p.id
             WHERE d.trashed_at IS NOT NULL AND (d.parent_id IS NULL OR p.trashed_at IS NULL)
             ORDER BY d.trashed_at DESC LIMIT 500",
        )?;
        let rows = stmt
            .query_map([], row_to_entry)?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        Ok(rows)
    }

    pub fn empty_bin_ids(&self) -> Result<Vec<String>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare("SELECT id FROM drive_entries WHERE trashed_at IS NOT NULL")?;
        let ids = stmt
            .query_map([], |r| r.get::<_, String>(0))?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        Ok(ids)
    }

    pub fn make_entry_copy(&self, entry_id: &str) -> Result<DriveEntryRecord> {
        let orig = self
            .get_entry(entry_id)?
            .ok_or_else(|| anyhow!("entry not found: {entry_id}"))?;
        if orig.is_dir {
            return Err(anyhow!("folder duplication not supported; copy individual files"));
        }
        let now = Utc::now().timestamp();
        let mut copy_name = format!("Copy of {}", orig.name);
        let conn = self.conn.lock().unwrap();
        for suffix in 2..=50 {
            let exists: bool = conn
                .query_row(
                    "SELECT COUNT(*) > 0 FROM drive_entries WHERE root_id = ?1 AND parent_id IS ?2 AND name = ?3",
                    params![orig.root_id, orig.parent_id, copy_name],
                    |r| r.get(0),
                )
                .unwrap_or(false);
            if !exists {
                break;
            }
            copy_name = format!("Copy ({suffix}) of {}", orig.name);
        }
        drop(conn);

        let rec = DriveEntryRecord {
            id: uuid::Uuid::new_v4().to_string(),
            root_id: orig.root_id,
            parent_id: orig.parent_id,
            name: copy_name,
            is_dir: false,
            size_bytes: orig.size_bytes,
            mime_type: orig.mime_type,
            sha256_hex: orig.sha256_hex,
            modified_unix: now,
            created_unix: now,
            vault_id: orig.vault_id,
            is_chunked: orig.is_chunked,
            chunk_count: orig.chunk_count,
            chunk_manifest_json: orig.chunk_manifest_json,
            telegram_msg_id: orig.telegram_msg_id,
            telegram_file_id: orig.telegram_file_id,
            has_thumbnail: orig.has_thumbnail,
            is_starred: false,
            trashed_at: None,
        };
        self.insert_entry(&rec)?;
        Ok(rec)
    }

    pub fn list_all_folders(&self, root_id: &str) -> Result<Vec<DriveEntryRecord>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, root_id, parent_id, name, is_dir, size_bytes, mime_type, sha256_hex,
                    modified_unix, created_unix, vault_id, is_chunked, chunk_count,
                    chunk_manifest_json, telegram_msg_id, telegram_file_id, has_thumbnail,
                    is_starred, trashed_at
             FROM drive_entries
             WHERE root_id = ?1 AND is_dir = 1 AND trashed_at IS NULL
             ORDER BY name ASC",
        )?;
        let rows = stmt
            .query_map(params![root_id], row_to_entry)?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        Ok(rows)
    }
}

fn row_to_entry(r: &rusqlite::Row<'_>) -> rusqlite::Result<DriveEntryRecord> {
    Ok(DriveEntryRecord {
        id: r.get(0)?,
        root_id: r.get(1)?,
        parent_id: r.get(2)?,
        name: r.get(3)?,
        is_dir: r.get::<_, i32>(4)? != 0,
        size_bytes: r.get::<_, i64>(5)? as u64,
        mime_type: r.get(6)?,
        sha256_hex: r.get(7)?,
        modified_unix: r.get(8)?,
        created_unix: r.get(9)?,
        vault_id: r.get(10)?,
        is_chunked: r.get::<_, i32>(11)? != 0,
        chunk_count: r.get::<_, i64>(12)? as u32,
        chunk_manifest_json: r.get(13)?,
        telegram_msg_id: r.get(14)?,
        telegram_file_id: r.get(15)?,
        has_thumbnail: r.get::<_, i32>(16)? != 0,
        is_starred: r.get::<_, i32>(17)? != 0,
        trashed_at: r.get(18)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dpapi_and_encrypted_kv_roundtrip() {
        let repo = DatabaseRepo::open_in_memory().expect("open memory db");
        assert!(!repo.is_unlocked());
        repo.unlock_with_dpapi().expect("unlock dpapi");
        assert!(repo.is_unlocked());

        repo.set_secret("telegram_api_hash", b"0123456789abcdef0123456789abcdef")
            .expect("store secret");
        let got = repo
            .get_secret("telegram_api_hash")
            .expect("load secret")
            .expect("present");
        assert_eq!(got.as_slice(), b"0123456789abcdef0123456789abcdef");
    }

    #[test]
    fn deduplicates_null_parent_entries_and_resets_account_volume() {
        let repo = DatabaseRepo::open_in_memory().expect("open memory db");
        let ch = repo
            .upsert_channel_root(999, Some(1), "hello", "")
            .expect("channel root");

        let make_file = |id: &str, root_id: &str, name: &str, msg_id: i32, sz: u64| DriveEntryRecord {
            id: id.into(),
            root_id: root_id.into(),
            parent_id: None,
            name: name.into(),
            is_dir: false,
            size_bytes: sz,
            mime_type: "application/octet-stream".into(),
            sha256_hex: None,
            modified_unix: 100,
            created_unix: 100,
            vault_id: None,
            is_chunked: false,
            chunk_count: 1,
            chunk_manifest_json: None,
            telegram_msg_id: Some(msg_id),
            telegram_file_id: None,
            has_thumbnail: false,
            is_starred: false,
            trashed_at: None,
        };

        // Re-inserting with NULL parent_id must deduplicate instead of inflating volume.
        repo.insert_entry(&make_file("e1", "saved_messages", "a.zip", 42, 1024))
            .unwrap();
        repo.insert_entry(&make_file("e2", "saved_messages", "a.zip", 42, 1024))
            .unwrap();
        repo.insert_entry(&make_file("e3", &ch.id, "b.txt", 77, 691))
            .unwrap();

        let saved = repo.get_root("saved_messages").unwrap().unwrap();
        assert_eq!(saved.item_count, 1);
        assert_eq!(saved.total_bytes, 1024);

        repo.reset_account_data().unwrap();
        let roots = repo.list_roots().unwrap();
        assert_eq!(roots.len(), 1);
        assert_eq!(roots[0].id, "saved_messages");
        assert_eq!(roots[0].total_bytes, 0);
        assert_eq!(roots[0].item_count, 0);
    }
}
