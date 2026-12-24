PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;
PRAGMA synchronous = NORMAL;

-- Encrypted local key-value secrets (DPAPI / Argon2id + AES-256-GCM blobs)
CREATE TABLE IF NOT EXISTS secure_kv (
    key TEXT PRIMARY KEY,
    nonce BLOB NOT NULL,
    ciphertext BLOB NOT NULL,
    updated_at INTEGER NOT NULL
);

-- Storage roots: Saved Messages (root_kind='saved_messages') and private Channels ('channel')
CREATE TABLE IF NOT EXISTS drive_roots (
    id TEXT PRIMARY KEY,
    root_kind TEXT NOT NULL CHECK (root_kind IN ('saved_messages', 'channel')),
    title TEXT NOT NULL,
    channel_id INTEGER,
    access_hash INTEGER,
    about TEXT NOT NULL DEFAULT '',
    total_bytes INTEGER NOT NULL DEFAULT 0,
    item_count INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);

-- Virtual hierarchy inside Saved Messages and linked Channels
CREATE TABLE IF NOT EXISTS drive_entries (
    id TEXT PRIMARY KEY,
    root_id TEXT NOT NULL REFERENCES drive_roots(id) ON DELETE CASCADE,
    parent_id TEXT REFERENCES drive_entries(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    is_dir INTEGER NOT NULL CHECK (is_dir IN (0, 1)),
    size_bytes INTEGER NOT NULL DEFAULT 0,
    mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
    sha256_hex TEXT,
    modified_unix INTEGER NOT NULL,
    created_unix INTEGER NOT NULL,
    vault_id TEXT REFERENCES vault_keys(id) ON DELETE SET NULL,
    is_chunked INTEGER NOT NULL DEFAULT 0,
    chunk_count INTEGER NOT NULL DEFAULT 1,
    -- JSON array of { part_index, msg_id, size_bytes, sha256_hex }
    chunk_manifest_json TEXT,
    telegram_msg_id INTEGER,
    telegram_file_id TEXT,
    has_thumbnail INTEGER NOT NULL DEFAULT 0,
    is_starred INTEGER NOT NULL DEFAULT 0,
    trashed_at INTEGER,
    UNIQUE(root_id, parent_id, name)
);

CREATE INDEX IF NOT EXISTS idx_entries_parent ON drive_entries(root_id, parent_id, is_dir DESC, name ASC);
CREATE INDEX IF NOT EXISTS idx_entries_msg ON drive_entries(root_id, telegram_msg_id);

-- Client-side AES-256-GCM Vault keys (per-folder or per-file encryption)
CREATE TABLE IF NOT EXISTS vault_keys (
    id TEXT PRIMARY KEY,
    label TEXT NOT NULL,
    kdf_salt BLOB NOT NULL,
    -- Wrapped 32-byte DEK via Argon2id(passphrase) + AES-256-GCM
    wrapped_dek_nonce BLOB NOT NULL,
    wrapped_dek_ct BLOB NOT NULL,
    -- Wrapped 32-byte DEK via SHA-256(recovery_key) + AES-256-GCM for recovery export
    recovery_nonce BLOB NOT NULL,
    recovery_ct BLOB NOT NULL,
    created_at INTEGER NOT NULL
);

-- Durable background transfer queue
CREATE TABLE IF NOT EXISTS transfer_jobs (
    id TEXT PRIMARY KEY,
    kind TEXT NOT NULL CHECK (kind IN ('upload', 'remote_url_upload', 'download')),
    root_id TEXT NOT NULL,
    parent_id TEXT,
    entry_id TEXT,
    local_path TEXT,
    remote_url TEXT,
    name TEXT NOT NULL,
    bytes_done INTEGER NOT NULL DEFAULT 0,
    bytes_total INTEGER NOT NULL DEFAULT 0,
    part_index INTEGER NOT NULL DEFAULT 0,
    part_total INTEGER NOT NULL DEFAULT 1,
    zip_if_folder INTEGER NOT NULL DEFAULT 0,
    chunk_over_2gb INTEGER NOT NULL DEFAULT 1,
    vault_id TEXT,
    state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'paused', 'flood_wait', 'verifying', 'completed', 'failed', 'cancelled')),
    error_message TEXT,
    retry_count INTEGER NOT NULL DEFAULT 0,
    next_retry_unix INTEGER,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_transfers_state ON transfer_jobs(state, created_at ASC);

-- 3-way folder sync mappings
CREATE TABLE IF NOT EXISTS sync_mappings (
    id TEXT PRIMARY KEY,
    local_path TEXT NOT NULL UNIQUE,
    root_id TEXT NOT NULL REFERENCES drive_roots(id) ON DELETE CASCADE,
    remote_folder_id TEXT,
    direction TEXT NOT NULL CHECK (direction IN ('bidirectional', 'upload_only', 'download_only')),
    last_synced_unix INTEGER,
    created_at INTEGER NOT NULL
);

-- Baseline "Synced Tree" anchor for 3-way comparison (Local vs Remote vs Synced)
CREATE TABLE IF NOT EXISTS sync_tree_snapshots (
    mapping_id TEXT NOT NULL REFERENCES sync_mappings(id) ON DELETE CASCADE,
    rel_path TEXT NOT NULL,
    is_dir INTEGER NOT NULL,
    size_bytes INTEGER NOT NULL,
    mtime_unix INTEGER NOT NULL,
    sha256_hex TEXT,
    remote_entry_id TEXT,
    PRIMARY KEY (mapping_id, rel_path)
);

-- Encrypted thumbnail cache (AES-256-GCM encrypted bytes keyed by entry_id)
CREATE TABLE IF NOT EXISTS encrypted_thumbnails (
    entry_id TEXT PRIMARY KEY REFERENCES drive_entries(id) ON DELETE CASCADE,
    nonce BLOB NOT NULL,
    ciphertext BLOB NOT NULL,
    updated_at INTEGER NOT NULL
);
