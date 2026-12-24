use crate::db::repo::DatabaseRepo;
use anyhow::Result;
use grammers_session::storages::MemorySession;
use grammers_session::types::{DcOption, PeerId, PeerInfo, UpdateState, UpdatesState};
use grammers_session::{BoxFuture, Session, SessionData};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fmt;
use std::sync::{Arc, Mutex};

const SESSION_SECRET_KEY: &str = "grammers_session_v1";

#[derive(Clone, Serialize, Deserialize)]
struct SerializableSessionData {
    home_dc: i32,
    dc_options: HashMap<i32, DcOption>,
    peer_infos: HashMap<PeerId, PeerInfo>,
    updates_state: UpdatesState,
}

impl From<&SessionData> for SerializableSessionData {
    fn from(d: &SessionData) -> Self {
        Self {
            home_dc: d.home_dc,
            dc_options: d.dc_options.clone(),
            peer_infos: d.peer_infos.clone(),
            updates_state: d.updates_state.clone(),
        }
    }
}

#[derive(Debug)]
pub struct EncryptedSessionError(pub String);

impl fmt::Display for EncryptedSessionError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "encrypted session error: {}", self.0)
    }
}

impl std::error::Error for EncryptedSessionError {}

/// Wraps `grammers_session::storages::MemorySession` and persists every state mutation
/// into `DatabaseRepo` encrypted with Windows DPAPI + AES-256-GCM.
pub struct EncryptedSession {
    inner: Arc<MemorySession>,
    mirror: Mutex<SerializableSessionData>,
    repo: DatabaseRepo,
}

impl EncryptedSession {
    pub async fn load_or_create(repo: DatabaseRepo) -> Result<Self> {
        let mut data = SessionData::default();
        if let Some(secret) = repo.get_secret(SESSION_SECRET_KEY)? {
            if let Ok(saved) = serde_json::from_slice::<SerializableSessionData>(&secret) {
                data.home_dc = saved.home_dc;
                data.dc_options = saved.dc_options;
                data.peer_infos = saved.peer_infos;
                data.updates_state = saved.updates_state;
            }
        }
        let mirror = SerializableSessionData::from(&data);
        let inner = Arc::new(MemorySession::from(data));
        Ok(Self {
            inner,
            mirror: Mutex::new(mirror),
            repo,
        })
    }

    pub async fn persist(&self) -> std::result::Result<(), EncryptedSessionError> {
        let snapshot = self
            .mirror
            .lock()
            .map_err(|_| EncryptedSessionError("mirror lock poisoned".into()))?
            .clone();
        let json = serde_json::to_vec(&snapshot)
            .map_err(|e| EncryptedSessionError(e.to_string()))?;
        self.repo
            .set_secret(SESSION_SECRET_KEY, &json)
            .map_err(|e| EncryptedSessionError(e.to_string()))?;
        Ok(())
    }
}

impl Session for EncryptedSession {
    type Error = EncryptedSessionError;

    fn home_dc_id(&self) -> std::result::Result<i32, Self::Error> {
        self.inner
            .home_dc_id()
            .map_err(|e| EncryptedSessionError(e.to_string()))
    }

    fn set_home_dc_id(&self, dc_id: i32) -> BoxFuture<'_, std::result::Result<(), Self::Error>> {
        Box::pin(async move {
            self.inner
                .set_home_dc_id(dc_id)
                .await
                .map_err(|e| EncryptedSessionError(e.to_string()))?;
            if let Ok(mut m) = self.mirror.lock() {
                m.home_dc = dc_id;
            }
            self.persist().await
        })
    }

    fn dc_option(&self, dc_id: i32) -> std::result::Result<Option<DcOption>, Self::Error> {
        self.inner
            .dc_option(dc_id)
            .map_err(|e| EncryptedSessionError(e.to_string()))
    }

    fn set_dc_option(
        &self,
        dc_option: &DcOption,
    ) -> BoxFuture<'_, std::result::Result<(), Self::Error>> {
        let opt = dc_option.clone();
        Box::pin(async move {
            self.inner
                .set_dc_option(&opt)
                .await
                .map_err(|e| EncryptedSessionError(e.to_string()))?;
            if let Ok(mut m) = self.mirror.lock() {
                m.dc_options.insert(opt.id, opt);
            }
            self.persist().await
        })
    }

    fn peer(&self, peer: PeerId) -> BoxFuture<'_, std::result::Result<Option<PeerInfo>, Self::Error>> {
        Box::pin(async move {
            self.inner
                .peer(peer)
                .await
                .map_err(|e| EncryptedSessionError(e.to_string()))
        })
    }

    fn cache_peer(&self, peer: PeerInfo) -> BoxFuture<'_, std::result::Result<(), Self::Error>> {
        Box::pin(async move {
            self.inner
                .cache_peer(peer.clone())
                .await
                .map_err(|e| EncryptedSessionError(e.to_string()))?;
            if let Ok(mut m) = self.mirror.lock() {
                m.peer_infos
                    .entry(peer.id())
                    .or_insert_with(|| peer.clone())
                    .extend_info(&peer);
            }
            self.persist().await
        })
    }

    fn updates_state(&self) -> BoxFuture<'_, std::result::Result<UpdatesState, Self::Error>> {
        Box::pin(async move {
            self.inner
                .updates_state()
                .await
                .map_err(|e| EncryptedSessionError(e.to_string()))
        })
    }

    fn set_update_state(
        &self,
        update: UpdateState,
    ) -> BoxFuture<'_, std::result::Result<(), Self::Error>> {
        Box::pin(async move {
            self.inner
                .set_update_state(update)
                .await
                .map_err(|e| EncryptedSessionError(e.to_string()))?;
            let latest = self
                .inner
                .updates_state()
                .await
                .map_err(|e| EncryptedSessionError(e.to_string()))?;
            if let Ok(mut m) = self.mirror.lock() {
                m.updates_state = latest;
            }
            self.persist().await
        })
    }
}
