use crate::crypto::argon2_aes::{
    decrypt_reader_to_writer, VAULT_CHUNK_SIZE, VAULT_MAGIC, AES_TAG_LEN,
};
use crate::db::repo::{ChunkPart, DatabaseRepo, DriveRootRecord};
use crate::mtproto::chunked_io::{
    map_range_to_parts, plan_upload_parts, DEFAULT_CHUNK_BYTES,
    TELEGRAM_MAX_OBJECT_BYTES,
};
use crate::mtproto::encrypted_session::EncryptedSession;
use crate::server::router::RemoteByteProvider;
use anyhow::{anyhow, Result};
use base64::Engine;
use grammers_client::client::{LoginToken, PasswordToken};
use grammers_client::message::InputMessage;
use grammers_client::peer::Peer;
use grammers_client::{Client, InvocationError, SenderPool, SignInError};
use grammers_session::types::{PeerAuth, PeerId, PeerRef};
use grammers_tl_types as tl;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::io::{Cursor, SeekFrom};
use std::path::Path;
use std::pin::Pin;
use std::sync::{Arc, RwLock};
use std::task::{Context as TaskContext, Poll};
use std::time::{Duration, Instant};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncSeekExt, ReadBuf};
use tokio::sync::Mutex as AsyncMutex;
use zeroize::Zeroizing;

const API_CREDS_SECRET_KEY: &str = "telegram_api_creds_v1";
const ACTIVE_USER_ID_KEY: &str = "active_telegram_user_id_v1";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ApiCredentials {
    pub api_id: i32,
    pub api_hash: String,
}

#[derive(Debug, Clone)]
pub struct AuthenticatedUserInfo {
    pub id: i64,
    pub first_name: String,
    pub username: Option<String>,
    pub phone: Option<String>,
}

#[derive(Debug, Clone)]
pub enum QrStep {
    Token { qr_url: String, expires_unix: i64 },
    NeedPassword { hint: Option<String> },
    Authenticated(AuthenticatedUserInfo),
}

pub struct MtprotoService {
    pub repo: DatabaseRepo,
    client_slot: AsyncMutex<Option<Client>>,
    session_slot: AsyncMutex<Option<Arc<EncryptedSession>>>,
    self_peer_slot: AsyncMutex<Option<PeerRef>>,
    pending_login_token: AsyncMutex<Option<LoginToken>>,
    pending_password_token: AsyncMutex<Option<PasswordToken>>,
    pub unlocked_vault_deks: Arc<RwLock<HashMap<String, Zeroizing<[u8; 32]>>>>,
}

impl MtprotoService {
    pub fn new(repo: DatabaseRepo) -> Self {
        Self {
            repo,
            client_slot: AsyncMutex::new(None),
            session_slot: AsyncMutex::new(None),
            self_peer_slot: AsyncMutex::new(None),
            pending_login_token: AsyncMutex::new(None),
            pending_password_token: AsyncMutex::new(None),
            unlocked_vault_deks: Arc::new(RwLock::new(HashMap::new())),
        }
    }

    pub async fn save_api_credentials(&self, api_id: i32, api_hash: &str) -> Result<()> {
        if api_id <= 0 || api_hash.trim().is_empty() {
            return Err(anyhow!("api_id and api_hash must be non-empty"));
        }
        let creds = ApiCredentials {
            api_id,
            api_hash: api_hash.trim().to_string(),
        };
        let bytes = serde_json::to_vec(&creds)?;
        self.repo.set_secret(API_CREDS_SECRET_KEY, &bytes)?;

        // Reset any cached MTProto client/login tokens so subsequent requests
        // reconnect using the updated api_id / api_hash.
        *self.client_slot.lock().await = None;
        *self.session_slot.lock().await = None;
        *self.self_peer_slot.lock().await = None;
        *self.pending_login_token.lock().await = None;
        *self.pending_password_token.lock().await = None;
        Ok(())
    }

    /// Loads encrypted API credentials from DPAPI+AES-256-GCM store, falling back to
    /// optional git-ignored `.env.local` (`TELEVAULT_API_ID` / `TELEVAULT_API_HASH`) for dev.
    pub fn load_api_credentials(&self) -> Result<Option<ApiCredentials>> {
        if let Some(raw) = self.repo.get_secret(API_CREDS_SECRET_KEY)? {
            let creds: ApiCredentials = serde_json::from_slice(&raw)?;
            return Ok(Some(creds));
        }

        if let Some(dev_creds) = load_dev_env_local_credentials() {
            return Ok(Some(dev_creds));
        }
        Ok(None)
    }

    pub async fn ensure_connected(&self) -> Result<(Client, ApiCredentials)> {
        let creds = self
            .load_api_credentials()?
            .ok_or_else(|| anyhow!("Telegram API credentials not configured"))?;

        let mut guard = self.client_slot.lock().await;
        if let Some(c) = guard.as_ref() {
            return Ok((c.clone(), creds));
        }

        let session = Arc::new(EncryptedSession::load_or_create(self.repo.clone()).await?);
        let pool = SenderPool::new(Arc::clone(&session), creds.api_id);
        let client = Client::new(pool.handle);
        let runner = pool.runner;
        tokio::spawn(async move {
            runner.run().await;
        });

        *self.session_slot.lock().await = Some(session);
        *guard = Some(client.clone());
        Ok((client, creds))
    }

    pub async fn is_authorized(&self) -> Result<bool> {
        let (client, _) = self.ensure_connected().await?;
        Ok(client.is_authorized().await?)
    }

    pub async fn start_phone_login(&self, phone: &str) -> Result<String> {
        let (client, creds) = self.ensure_connected().await?;
        let token = client
            .request_login_code(phone.trim(), &creds.api_hash)
            .await
            .map_err(|e| anyhow!("request_login_code failed: {e}"))?;
        *self.pending_login_token.lock().await = Some(token);
        Ok("Code sent via Telegram / SMS".to_string())
    }

    pub async fn submit_login_code(&self, code: &str) -> Result<Result<AuthenticatedUserInfo, Option<String>>> {
        let (client, _) = self.ensure_connected().await?;
        let token = self
            .pending_login_token
            .lock()
            .await
            .take()
            .ok_or_else(|| anyhow!("no pending phone login token"))?;

        match client.sign_in(&token, code.trim()).await {
            Ok(user) => {
                if let Some(s) = self.session_slot.lock().await.as_ref() {
                    let _ = s.persist().await;
                }
                let info = user_to_info(&user);
                let _ = self.sync_active_account(info.id);
                Ok(Ok(info))
            }
            Err(SignInError::PasswordRequired(pw_token)) => {
                let hint = pw_token.hint().map(ToString::to_string);
                *self.pending_password_token.lock().await = Some(pw_token);
                Ok(Err(hint))
            }
            Err(SignInError::InvalidCode) => {
                *self.pending_login_token.lock().await = Some(token);
                Err(anyhow!("invalid verification code"))
            }
            Err(e) => Err(anyhow!("sign_in failed: {e}")),
        }
    }

    pub async fn submit_2fa_password(&self, password: &str) -> Result<AuthenticatedUserInfo> {
        let (client, _) = self.ensure_connected().await?;
        let pw_token = self
            .pending_password_token
            .lock()
            .await
            .take()
            .ok_or_else(|| anyhow!("no pending 2FA password prompt"))?;

        match client.check_password(pw_token, password.as_bytes()).await {
            Ok(user) => {
                if let Some(s) = self.session_slot.lock().await.as_ref() {
                    let _ = s.persist().await;
                }
                let info = user_to_info(&user);
                let _ = self.sync_active_account(info.id);
                Ok(info)
            }
            Err(SignInError::InvalidPassword(retry_token)) => {
                *self.pending_password_token.lock().await = Some(retry_token);
                Err(anyhow!("invalid 2FA cloud password"))
            }
            Err(e) => Err(anyhow!("2FA verification failed: {e}")),
        }
    }

    /// Exports a `tg://login?token=...` QR login challenge and polls until authorized or 2FA required.
    pub async fn poll_qr_login_step(&self) -> Result<QrStep> {
        let (client, creds) = self.ensure_connected().await?;
        let res = client
            .invoke(&tl::functions::auth::ExportLoginToken {
                api_id: creds.api_id,
                api_hash: creds.api_hash.clone(),
                except_ids: Vec::new(),
            })
            .await;

        match res {
            Ok(tl::enums::auth::LoginToken::Token(t)) => {
                let b64 = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(&t.token);
                Ok(QrStep::Token {
                    qr_url: format!("tg://login?token={b64}"),
                    expires_unix: t.expires as i64,
                })
            }
            Ok(tl::enums::auth::LoginToken::MigrateTo(m)) => {
                let imported = client
                    .invoke_in_dc(
                        m.dc_id,
                        &tl::functions::auth::ImportLoginToken { token: m.token },
                    )
                    .await
                    .map_err(|e| anyhow!("QR migrate failed: {e}"))?;
                match imported {
                    tl::enums::auth::LoginToken::Success(s) => {
                        self.handle_qr_auth_success(&client, s.authorization).await
                    }
                    _ => Err(anyhow!("unexpected QR migration state")),
                }
            }
            Ok(tl::enums::auth::LoginToken::Success(s)) => {
                self.handle_qr_auth_success(&client, s.authorization).await
            }
            Err(err) if err.is("SESSION_PASSWORD_NEEDED") => {
                let pw: tl::types::account::Password = client
                    .invoke(&tl::functions::account::GetPassword {})
                    .await
                    .map_err(|e| anyhow!("failed fetching 2FA params: {e}"))?
                    .into();
                let pw_token = PasswordToken::new(pw);
                let hint = pw_token.hint().map(ToString::to_string);
                *self.pending_password_token.lock().await = Some(pw_token);
                Ok(QrStep::NeedPassword { hint })
            }
            Err(e) => Err(anyhow!("QR login error: {e}")),
        }
    }

    async fn handle_qr_auth_success(
        &self,
        client: &Client,
        auth: tl::enums::auth::Authorization,
    ) -> Result<QrStep> {
        match auth {
            tl::enums::auth::Authorization::Authorization(a) => {
                let info = match a.user {
                    tl::enums::User::User(u) => AuthenticatedUserInfo {
                        id: u.id,
                        first_name: u.first_name.unwrap_or_default(),
                        username: u.username,
                        phone: u.phone,
                    },
                    tl::enums::User::Empty(u) => AuthenticatedUserInfo {
                        id: u.id,
                        first_name: String::new(),
                        username: None,
                        phone: None,
                    },
                };
                if let Some(s) = self.session_slot.lock().await.as_ref() {
                    let _ = s.persist().await;
                }
                let _ = self.sync_active_account(info.id);
                let _ = client.invoke(&tl::functions::updates::GetState {}).await;
                Ok(QrStep::Authenticated(info))
            }
            tl::enums::auth::Authorization::SignUpRequired(_) => {
                Err(anyhow!("Telegram account must be registered in official app first"))
            }
        }
    }

    fn sync_active_account(&self, user_id: i64) -> Result<()> {
        if let Ok(Some(raw)) = self.repo.get_secret(ACTIVE_USER_ID_KEY) {
            if let Ok(prev_str) = std::str::from_utf8(&raw) {
                if let Ok(prev_id) = prev_str.trim().parse::<i64>() {
                    if prev_id != user_id {
                        self.repo.reset_account_data()?;
                    }
                }
            }
        }
        self.repo
            .set_secret(ACTIVE_USER_ID_KEY, user_id.to_string().as_bytes())?;
        Ok(())
    }

    pub async fn delete_remote_messages(&self, root_id: &str, msg_ids: &[i32]) -> Result<()> {
        if msg_ids.is_empty() {
            return Ok(());
        }
        let (client, _) = self.ensure_connected().await?;
        let peer = self.resolve_peer_ref_for_root(&client, root_id).await?;
        for batch in msg_ids.chunks(100) {
            invoke_with_flood_backoff(|| {
                let client = client.clone();
                let batch_vec = batch.to_vec();
                async move {
                    client.delete_messages(peer, &batch_vec).await
                }
            })
            .await?;
        }
        Ok(())
    }

    pub async fn logout(&self) -> Result<()> {
        if let Some(client) = self.client_slot.lock().await.take() {
            let _ = client.sign_out().await;
            client.disconnect();
        }
        *self.self_peer_slot.lock().await = None;
        let _ = self.repo.delete_secret("grammers_session_v1");
        Ok(())
    }

    /// Scans recent media messages from a Telegram root (Saved Messages or Channel)
    /// into the local virtual filesystem index.
    pub async fn index_remote_root(&self, root_id: &str, max_messages: usize) -> Result<u32> {
        use crate::db::repo::DriveEntryRecord;
        use grammers_client::media::Media;
        use uuid::Uuid;

        let (client, _) = self.ensure_connected().await?;
        let peer = self.resolve_peer_ref_for_root(&client, root_id).await?;
        let mut iter = client.iter_messages(peer);
        let mut count = 0u32;
        let mut seen = 0usize;

        while let Some(msg) = iter.next().await? {
            seen += 1;
            if seen > max_messages {
                break;
            }
            let Some(media) = msg.media() else { continue };
            let (name, size_bytes, mime_type) = match media {
                Media::Document(doc) => {
                    let n = doc
                        .name()
                        .filter(|s| !s.is_empty())
                        .map(ToString::to_string)
                        .unwrap_or_else(|| format!("document_{}.bin", msg.id()));
                    let sz = doc.size().unwrap_or(0) as u64;
                    let mime = doc
                        .mime_type()
                        .unwrap_or("application/octet-stream")
                        .to_string();
                    (n, sz, mime)
                }
                Media::Photo(photo) => {
                    let sz = photo.size().unwrap_or(0) as u64;
                    (
                        format!("photo_{}.jpg", msg.id()),
                        sz,
                        "image/jpeg".to_string(),
                    )
                }
                _ => continue,
            };

            let ts = msg.date().as_second();
            let rec = DriveEntryRecord {
                id: Uuid::new_v4().to_string(),
                root_id: root_id.to_string(),
                parent_id: None,
                name,
                is_dir: false,
                size_bytes,
                mime_type,
                sha256_hex: None,
                modified_unix: ts,
                created_unix: ts,
                vault_id: None,
                is_chunked: false,
                chunk_count: 1,
                chunk_manifest_json: None,
                telegram_msg_id: Some(msg.id()),
                telegram_file_id: None,
                has_thumbnail: false,
                is_starred: false,
                trashed_at: None,
            };
            let _ = self.repo.insert_entry(&rec);
            count += 1;
        }
        Ok(count)
    }

    /// Creates a new private Telegram Channel (`broadcast: true`) to act as a top-level TeleVault folder.
    pub async fn create_private_channel_root(&self, title: &str, about: &str) -> Result<DriveRootRecord> {
        let (client, _) = self.ensure_connected().await?;
        let updates = invoke_with_flood_backoff(|| async {
            client
                .invoke(&tl::functions::channels::CreateChannel {
                    broadcast: true,
                    megagroup: false,
                    for_import: false,
                    forum: false,
                    title: title.to_string(),
                    about: about.to_string(),
                    geo_point: None,
                    address: None,
                    ttl_period: None,
                })
                .await
        })
        .await?;

        let chats = match updates {
            tl::enums::Updates::Updates(u) => u.chats,
            tl::enums::Updates::Combined(u) => u.chats,
            _ => Vec::new(),
        };

        for c in chats {
            if let tl::enums::Chat::Channel(ch) = c {
                return self
                    .repo
                    .upsert_channel_root(ch.id, ch.access_hash, &ch.title, about);
            }
        }
        Err(anyhow!("Telegram did not return created channel details"))
    }

    /// Links an existing Telegram Channel from user's dialogs into TeleVault roots.
    pub async fn link_existing_channel_root(&self, channel_id: i64) -> Result<DriveRootRecord> {
        let (client, _) = self.ensure_connected().await?;
        let mut dialogs = client.iter_dialogs();
        while let Some(d) = dialogs.next().await? {
            if let Peer::Channel(ch) = d.peer() {
                if ch.raw.id == channel_id {
                    return self.repo.upsert_channel_root(
                        ch.raw.id,
                        ch.raw.access_hash,
                        ch.title(),
                        "",
                    );
                }
            }
        }
        Err(anyhow!("channel {channel_id} not found in account dialogs"))
    }

    pub async fn resolve_peer_ref_for_root(&self, client: &Client, root_id: &str) -> Result<PeerRef> {
        let root = self
            .repo
            .get_root(root_id)?
            .ok_or_else(|| anyhow!("unknown drive root: {root_id}"))?;
        if root.root_kind == "saved_messages" {
            let mut cached = self.self_peer_slot.lock().await;
            if let Some(p) = *cached {
                return Ok(p);
            }
            let me = client
                .get_me()
                .await
                .map_err(|e| anyhow!("failed resolving logged-in user for Saved Messages: {e}"))?;
            let _ = self.sync_active_account(me.id().bare_id_unchecked());
            let peer = match me.to_ref().await {
                Ok(Some(p)) => p,
                _ => PeerRef {
                    id: me.id(),
                    auth: PeerAuth::default(),
                },
            };
            *cached = Some(peer);
            Ok(peer)
        } else {
            let cid = root
                .channel_id
                .ok_or_else(|| anyhow!("channel root missing channel_id"))?;
            let hash = root.access_hash.unwrap_or(0);
            Ok(PeerRef {
                id: PeerId::channel_unchecked(cid),
                auth: PeerAuth::from_hash(hash),
            })
        }
    }

    /// Uploads a local file (respecting the 2,000,000,000-byte per-object cap, chunking if enabled)
    /// into Saved Messages or a Channel root, returning `(primary_msg_id, parts)`.
    pub async fn upload_local_file_parts<F>(
        &self,
        root_id: &str,
        local_path: &Path,
        display_name: &str,
        chunk_over_2gb: bool,
        mut on_progress: F,
    ) -> Result<(i32, Vec<ChunkPart>)>
    where
        F: FnMut(u64, u64, u32, u32) + Send,
    {
        let (client, _) = self.ensure_connected().await?;
        let peer = self.resolve_peer_ref_for_root(&client, root_id).await?;
        let total_size = tokio::fs::metadata(local_path).await?.len();
        let slices = plan_upload_parts(
            total_size,
            if chunk_over_2gb {
                DEFAULT_CHUNK_BYTES
            } else {
                TELEGRAM_MAX_OBJECT_BYTES
            },
            chunk_over_2gb,
        )?;

        let mut parts = Vec::with_capacity(slices.len());
        let mut uploaded_so_far = 0u64;

        for slice in &slices {
            let mut file = tokio::fs::File::open(local_path).await?;
            file.seek(SeekFrom::Start(slice.offset)).await?;
            let limited = file.take(slice.len);

            let part_name = if slices.len() == 1 {
                display_name.to_string()
            } else {
                format!("{display_name}.part{:03}", slice.part_index + 1)
            };

            let part_idx_1 = slice.part_index + 1;
            let total_parts = slice.total_parts;
            let mut progress_reader = ProgressReader::new(limited, |part_read| {
                on_progress(
                    uploaded_so_far.saturating_add(part_read),
                    total_size,
                    part_idx_1,
                    total_parts,
                );
            });

            let uploaded = client
                .upload_stream(&mut progress_reader, slice.len as usize, part_name.clone())
                .await
                .map_err(|e| anyhow!("upload_stream failed for {part_name}: {e}"))?;
            drop(progress_reader);

            let msg = invoke_with_flood_backoff(|| {
                let client = client.clone();
                let uploaded = uploaded.clone();
                let caption = format!("TeleVault::{part_name}");
                async move {
                    client
                        .send_message(
                            peer,
                            InputMessage::new().text(caption).document(uploaded),
                        )
                        .await
                }
            })
            .await?;

            uploaded_so_far += slice.len;
            on_progress(
                uploaded_so_far,
                total_size,
                slice.part_index + 1,
                slice.total_parts,
            );

            parts.push(ChunkPart {
                part_index: slice.part_index,
                msg_id: msg.id(),
                size_bytes: slice.len,
                sha256_hex: String::new(),
            });
        }

        let primary_msg_id = parts
            .first()
            .map(|p| p.msg_id)
            .ok_or_else(|| anyhow!("no uploaded parts produced"))?;
        Ok((primary_msg_id, parts))
    }

    /// Downloads all parts of an entry into an async callback sink.
    pub async fn download_entry_chunks<F>(
        &self,
        entry_id: &str,
        mut on_chunk: F,
    ) -> Result<u64>
    where
        F: FnMut(&[u8]) -> Result<()>,
    {
        let (client, _) = self.ensure_connected().await?;
        let entry = self
            .repo
            .get_entry(entry_id)?
            .ok_or_else(|| anyhow!("entry not found: {entry_id}"))?;
        let peer = self.resolve_peer_ref_for_root(&client, &entry.root_id).await?;

        let msg_ids: Vec<i32> = if entry.is_chunked {
            let json = entry
                .chunk_manifest_json
                .as_deref()
                .ok_or_else(|| anyhow!("chunked entry missing manifest"))?;
            let parts: Vec<ChunkPart> = serde_json::from_str(json)?;
            parts.into_iter().map(|p| p.msg_id).collect()
        } else {
            let mid = entry
                .telegram_msg_id
                .ok_or_else(|| anyhow!("entry missing telegram_msg_id"))?;
            vec![mid]
        };

        let mut total_written = 0u64;
        for id_batch in msg_ids.chunks(100) {
            let msgs = client.get_messages_by_id(peer, id_batch).await?;
            for msg_opt in msgs {
                let msg = msg_opt.ok_or_else(|| anyhow!("Telegram message deleted or inaccessible"))?;
                let media = msg
                    .media()
                    .ok_or_else(|| anyhow!("message {} has no downloadable media", msg.id()))?;
                let mut iter = client.iter_download(&media);
                while let Some(chunk) = iter.next().await? {
                    on_chunk(&chunk)?;
                    total_written += chunk.len() as u64;
                }
            }
        }
        Ok(total_written)
    }

    /// Reads an exact inclusive byte range from a Telegram entry (or decrypts Vault payload if locked/unlocked).
    async fn read_telegram_message_range(
        &self,
        client: &Client,
        peer: PeerRef,
        msg_id: i32,
        local_start: u64,
        local_end: u64,
    ) -> Result<Vec<u8>> {
        let msgs = client.get_messages_by_id(peer, &[msg_id]).await?;
        let msg = msgs
            .into_iter()
            .next()
            .flatten()
            .ok_or_else(|| anyhow!("Telegram message {msg_id} not found"))?;
        let media = msg
            .media()
            .ok_or_else(|| anyhow!("message {msg_id} has no media"))?;

        // grammers DownloadIter defaults to 512 KiB chunks (MAX_CHUNK_SIZE)
        let chunk_sz = 512 * 1024u64;
        let skip_chunks = (local_start / chunk_sz) as i32;
        let mut cursor_pos = (skip_chunks as u64) * chunk_sz;
        let needed_len = (local_end - local_start + 1) as usize;
        let mut out = Vec::with_capacity(needed_len);

        let mut iter = client.iter_download(&media).skip_chunks(skip_chunks);
        while let Some(chunk) = iter.next().await? {
            let chunk_end = cursor_pos + chunk.len() as u64;
            if chunk_end > local_start {
                let slice_start = local_start.saturating_sub(cursor_pos) as usize;
                let slice_end = ((local_end + 1) - cursor_pos).min(chunk.len() as u64) as usize;
                if slice_start < slice_end {
                    out.extend_from_slice(&chunk[slice_start..slice_end]);
                }
            }
            cursor_pos = chunk_end;
            if cursor_pos > local_end {
                break;
            }
        }
        Ok(out)
    }
}

#[async_trait::async_trait]
impl RemoteByteProvider for MtprotoService {
    async fn read_entry_range(
        &self,
        entry_id: &str,
        start: u64,
        end_inclusive: u64,
    ) -> Result<Vec<u8>> {
        let entry = self
            .repo
            .get_entry(entry_id)?
            .ok_or_else(|| anyhow!("entry not found: {entry_id}"))?;
        let (client, _) = self.ensure_connected().await?;
        let peer = self.resolve_peer_ref_for_root(&client, &entry.root_id).await?;

        // If Vault-encrypted, fail closed if locked!
        if let Some(vault_id) = &entry.vault_id {
            let dek = {
                let guard = self.unlocked_vault_deks.read().unwrap();
                guard
                    .get(vault_id)
                    .cloned()
                    .ok_or_else(|| anyhow!("vault {vault_id} is locked; unlock before streaming"))?
            };
            // Download encrypted bytes and decrypt chunked TVENC1 stream
            let mut encrypted = Vec::new();
            self.download_entry_chunks(entry_id, |c| {
                encrypted.extend_from_slice(c);
                Ok(())
            })
            .await?;
            if encrypted.len() < VAULT_MAGIC.len() + 20 {
                return Err(anyhow!("corrupt vault object"));
            }
            let mut plain = Vec::new();
            decrypt_reader_to_writer(&dek, Cursor::new(&encrypted), &mut plain)?;
            let end = end_inclusive.min(plain.len().saturating_sub(1) as u64) as usize;
            let st = (start as usize).min(end);
            let _ = (VAULT_CHUNK_SIZE, AES_TAG_LEN);
            return Ok(plain[st..=end].to_vec());
        }

        if entry.is_chunked {
            let json = entry
                .chunk_manifest_json
                .as_deref()
                .ok_or_else(|| anyhow!("missing chunk manifest"))?;
            let parts: Vec<ChunkPart> = serde_json::from_str(json)?;
            let sizes: Vec<u64> = parts.iter().map(|p| p.size_bytes).collect();
            let spans = map_range_to_parts(&sizes, start, end_inclusive)?;
            let mut out = Vec::new();
            for (idx, l_start, l_end) in spans {
                let msg_id = parts[idx].msg_id;
                let part_bytes = self
                    .read_telegram_message_range(&client, peer, msg_id, l_start, l_end)
                    .await?;
                out.extend_from_slice(&part_bytes);
            }
            Ok(out)
        } else {
            let msg_id = entry
                .telegram_msg_id
                .ok_or_else(|| anyhow!("missing telegram_msg_id"))?;
            self.read_telegram_message_range(&client, peer, msg_id, start, end_inclusive)
                .await
        }
    }
}

/// Exponential backoff wrapper for Telegram `FLOOD_WAIT_<N>` and transient RPC errors.
pub async fn invoke_with_flood_backoff<T, F, Fut>(mut op: F) -> Result<T>
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = std::result::Result<T, InvocationError>>,
{
    let mut attempt = 0u32;
    loop {
        match op().await {
            Ok(v) => return Ok(v),
            Err(InvocationError::Rpc(rpc)) if rpc.name.starts_with("FLOOD_WAIT_") || rpc.code == 420 => {
                let base_wait = rpc.value.unwrap_or(5) as u64;
                let backoff = (base_wait + (1u64 << attempt.min(5))).min(300);
                attempt += 1;
                if attempt > 6 {
                    return Err(anyhow!("exceeded FloodWait retries ({}s)", backoff));
                }
                tokio::time::sleep(Duration::from_secs(backoff)).await;
            }
            Err(e) => return Err(anyhow!("MTProto RPC error: {e}")),
        }
    }
}

struct ProgressReader<R, F> {
    inner: R,
    bytes_read: u64,
    last_emit_bytes: u64,
    last_emit_at: Instant,
    on_bytes: F,
}

impl<R, F> ProgressReader<R, F> {
    fn new(inner: R, on_bytes: F) -> Self {
        Self {
            inner,
            bytes_read: 0,
            last_emit_bytes: 0,
            last_emit_at: Instant::now(),
            on_bytes,
        }
    }
}

impl<R: AsyncRead + Unpin, F: FnMut(u64) + Unpin> AsyncRead for ProgressReader<R, F> {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut TaskContext<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        let before = buf.filled().len();
        let res = Pin::new(&mut self.inner).poll_read(cx, buf);
        if let Poll::Ready(Ok(())) = &res {
            let delta = (buf.filled().len() - before) as u64;
            if delta > 0 {
                self.bytes_read = self.bytes_read.saturating_add(delta);
                let elapsed = self.last_emit_at.elapsed();
                if self.bytes_read.saturating_sub(self.last_emit_bytes) >= 256 * 1024
                    || elapsed >= Duration::from_millis(250)
                {
                    let total = self.bytes_read;
                    self.last_emit_bytes = total;
                    self.last_emit_at = Instant::now();
                    (self.on_bytes)(total);
                }
            }
        }
        res
    }
}

fn user_to_info(user: &grammers_client::peer::User) -> AuthenticatedUserInfo {
    AuthenticatedUserInfo {
        id: user.id().bare_id_unchecked(),
        first_name: user.first_name().unwrap_or_default().to_string(),
        username: user.username().map(ToString::to_string),
        phone: user.phone().map(ToString::to_string),
    }
}

/// Optional git-ignored `.env.local` loader for local developer convenience.
pub fn load_dev_env_local_credentials() -> Option<ApiCredentials> {
    let candidates = [".env.local", "../.env.local"];
    for path in candidates {
        if let Ok(content) = std::fs::read_to_string(path) {
            let mut api_id: Option<i32> = None;
            let mut api_hash: Option<String> = None;
            for line in content.lines() {
                let line = line.trim();
                if line.is_empty() || line.starts_with('#') {
                    continue;
                }
                if let Some((k, v)) = line.split_once('=') {
                    let val = v.trim().trim_matches('"').trim_matches('\'');
                    match k.trim() {
                        "TELEVAULT_API_ID" => api_id = val.parse().ok(),
                        "TELEVAULT_API_HASH" => api_hash = Some(val.to_string()),
                        _ => {}
                    }
                }
            }
            if let (Some(id), Some(hash)) = (api_id, api_hash) {
                if id > 0 && !hash.is_empty() {
                    return Some(ApiCredentials {
                        api_id: id,
                        api_hash: hash,
                    });
                }
            }
        }
    }
    None
}
