use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CoreStatus {
    pub initialized: bool,
    pub db_locked: bool,
    pub has_api_creds: bool,
    pub session_authenticated: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ApiCredsPreviewDto {
    pub configured: bool,
    pub api_id_hint: Option<i32>,
    pub from_env_local: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuthUserDto {
    pub id: i64,
    pub first_name: String,
    pub username: Option<String>,
    pub phone: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum AuthPromptState {
    NeedApiCredentials,
    CodeSent { message: String },
    NeedPassword { hint: Option<String> },
    Authenticated(AuthUserDto),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum QrLoginEvent {
    Token { qr_url: String, expires_unix: i64 },
    NeedPassword { hint: Option<String> },
    Authenticated(AuthUserDto),
    Error(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum RootKindDto {
    SavedMessages,
    Channel,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DriveRootDto {
    pub id: String,
    pub kind: RootKindDto,
    pub title: String,
    pub channel_id: Option<i64>,
    pub total_bytes: u64,
    pub item_count: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DriveEntryDto {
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
    pub is_locked: bool,
    pub is_chunked: bool,
    pub chunk_count: u32,
    pub telegram_msg_id: Option<i32>,
    pub has_thumbnail: bool,
    pub is_starred: bool,
    pub trashed_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SlidePreviewDto {
    pub slide_number: u32,
    pub title: String,
    pub bullets: Vec<String>,
    pub notes: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SheetPreviewDto {
    pub name: String,
    pub rows: Vec<Vec<String>>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DocumentPreviewDto {
    pub kind: String,
    pub text_content: Option<String>,
    pub slides: Vec<SlidePreviewDto>,
    pub sheets: Vec<SheetPreviewDto>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PagedEntriesDto {
    pub total_count: u64,
    pub items: Vec<DriveEntryDto>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadRequestDto {
    pub local_path: String,
    pub root_id: String,
    pub parent_id: Option<String>,
    pub zip_if_folder: bool,
    pub chunk_over_2gb: bool,
    pub vault_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransferJobDto {
    pub id: String,
    pub kind: String,
    pub name: String,
    pub bytes_done: u64,
    pub bytes_total: u64,
    pub part_index: u32,
    pub part_total: u32,
    pub state: String,
    pub error_message: Option<String>,
    pub next_retry_unix: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransferSnapshotDto {
    pub active_uploads: u8,
    pub active_downloads: u8,
    pub jobs: Vec<TransferJobDto>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SyncDirectionDto {
    Bidirectional,
    UploadOnly,
    DownloadOnly,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ConflictChoiceDto {
    KeepLocal,
    KeepRemote,
    KeepBoth,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncMappingDto {
    pub id: String,
    pub local_path: String,
    pub root_id: String,
    pub remote_folder_id: Option<String>,
    pub direction: SyncDirectionDto,
    pub last_synced_unix: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncConflictDto {
    pub rel_path: String,
    pub local_size: u64,
    pub local_mtime: i64,
    pub remote_size: u64,
    pub remote_mtime: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncPlanPreviewDto {
    pub mapping_id: String,
    pub uploads: u32,
    pub downloads: u32,
    pub local_deletes: u32,
    pub remote_deletes: u32,
    pub deletion_ratio: f64,
    pub requires_mass_delete_confirm: bool,
    pub paused_remote_offline: bool,
    pub block_reason: Option<String>,
    pub conflicts: Vec<SyncConflictDto>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConflictResolutionDto {
    pub rel_path: String,
    pub choice: ConflictChoiceDto,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VaultKeyDto {
    pub id: String,
    pub label: String,
    pub is_unlocked: bool,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RecoveryKeyBundleDto {
    pub vault_id: String,
    pub recovery_key_hex: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LoopbackServerConfigDto {
    pub webdav_enabled: bool,
    pub webdav_writable: bool,
    pub api_enabled: bool,
    pub port: u16,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LoopbackServerStatusDto {
    pub running: bool,
    pub bind_addr: String,
    pub port: u16,
    pub webdav_url: Option<String>,
    pub api_base_url: Option<String>,
    pub token_sha256_prefix: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ElevatedActionDto {
    EnableWebClientService,
    ConfigureLoopbackFirewall,
    RegisterExplorerContextMenu,
    UnregisterExplorerContextMenu,
    QueryAdminStatus,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WindowsIntegrationStatusDto {
    pub webclient_running: bool,
    pub webclient_start_mode: String,
    pub firewall_rule_present: bool,
    pub context_menu_registered: bool,
    pub message: String,
}
