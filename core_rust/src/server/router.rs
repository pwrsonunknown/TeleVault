use crate::crypto::token::{generate_capability_token, verify_capability_token};
use crate::db::repo::DatabaseRepo;
use crate::server::{local_api, media_stream, webdav};
use anyhow::Result;
use axum::Router;
use serde::{Deserialize, Serialize};
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::{Arc, RwLock};
use tokio::sync::oneshot;
use tokio::task::JoinHandle;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LoopbackServerSettings {
    pub webdav_enabled: bool,
    pub webdav_writable: bool,
    pub api_enabled: bool,
    pub port: u16,
}

impl Default for LoopbackServerSettings {
    fn default() -> Self {
        Self {
            webdav_enabled: false,
            webdav_writable: false,
            api_enabled: false,
            port: 8551,
        }
    }
}

/// Callback trait implemented by the MTProto client layer so media streaming and WebDAV
/// can stream byte ranges directly from Telegram or decrypted Vault chunks without circular coupling.
#[async_trait::async_trait]
pub trait RemoteByteProvider: Send + Sync + 'static {
    async fn read_entry_range(
        &self,
        entry_id: &str,
        start: u64,
        end_inclusive: u64,
    ) -> Result<Vec<u8>>;
}

#[derive(Clone)]
pub struct ServerSharedState {
    pub repo: DatabaseRepo,
    pub byte_provider: Option<Arc<dyn RemoteByteProvider>>,
    pub settings: Arc<RwLock<LoopbackServerSettings>>,
    pub token_sha256: Arc<RwLock<String>>,
    pub active_token_plaintext: Arc<RwLock<Option<String>>>,
}

impl ServerSharedState {
    pub fn new(repo: DatabaseRepo, byte_provider: Option<Arc<dyn RemoteByteProvider>>) -> Self {
        let (tok, hash) = generate_capability_token();
        Self {
            repo,
            byte_provider,
            settings: Arc::new(RwLock::new(LoopbackServerSettings::default())),
            token_sha256: Arc::new(RwLock::new(hash)),
            active_token_plaintext: Arc::new(RwLock::new(Some(tok))),
        }
    }

    pub fn verify_token(&self, candidate: &str) -> bool {
        let expected = self.token_sha256.read().unwrap();
        verify_capability_token(candidate, &expected)
    }

    pub fn rotate_token(&self) -> (String, String) {
        let (tok, hash) = generate_capability_token();
        *self.token_sha256.write().unwrap() = hash.clone();
        *self.active_token_plaintext.write().unwrap() = Some(tok.clone());
        (tok, hash)
    }
}

pub struct LoopbackServerHandle {
    pub state: ServerSharedState,
    shutdown_tx: Option<oneshot::Sender<()>>,
    join_handle: Option<JoinHandle<()>>,
    bound_port: Option<u16>,
}

impl LoopbackServerHandle {
    pub fn new(repo: DatabaseRepo, byte_provider: Option<Arc<dyn RemoteByteProvider>>) -> Self {
        Self {
            state: ServerSharedState::new(repo, byte_provider),
            shutdown_tx: None,
            join_handle: None,
            bound_port: None,
        }
    }

    pub fn is_running(&self) -> bool {
        self.shutdown_tx.is_some()
    }

    pub fn bound_port(&self) -> Option<u16> {
        self.bound_port
    }

    /// Starts or reconfigures the loopback HTTP server strictly bound to `127.0.0.1:<port>`.
    pub async fn start_or_rebind(&mut self, settings: LoopbackServerSettings) -> Result<u16> {
        self.stop().await;
        *self.state.settings.write().unwrap() = settings.clone();

        // Strictly loopback IPv4 (Invariant #1)
        let addr = SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), settings.port);
        let listener = tokio::net::TcpListener::bind(addr).await?;
        let actual_port = listener.local_addr()?.port();

        let app = build_router(self.state.clone());
        let (tx, rx) = oneshot::channel::<()>();

        let handle = tokio::spawn(async move {
            let server = axum::serve(listener, app).with_graceful_shutdown(async move {
                let _ = rx.await;
            });
            let _ = server.await;
        });

        self.shutdown_tx = Some(tx);
        self.join_handle = Some(handle);
        self.bound_port = Some(actual_port);
        Ok(actual_port)
    }

    pub async fn stop(&mut self) {
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(jh) = self.join_handle.take() {
            let _ = jh.await;
        }
        self.bound_port = None;
    }
}

pub fn build_router(state: ServerSharedState) -> Router {
    Router::new()
        .merge(media_stream::routes())
        .merge(webdav::routes())
        .merge(local_api::routes())
        .with_state(state)
}
