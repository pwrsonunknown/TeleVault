use crate::db::repo::DatabaseRepo;
use crate::mtproto::client::MtprotoService;
use crate::server::router::{LoopbackServerHandle, RemoteByteProvider};
use crate::sync::diff3::ThreeWayPlan;
use crate::transfers::queue::TransferQueueManager;
use anyhow::{anyhow, Result};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock};
use tokio::sync::Mutex as AsyncMutex;

pub(crate) struct AppRuntime {
    pub(crate) repo: DatabaseRepo,
    pub(crate) mtproto: Arc<MtprotoService>,
    pub(crate) transfers: Arc<TransferQueueManager>,
    pub(crate) server: AsyncMutex<LoopbackServerHandle>,
    pub(crate) pending_sync_plans: Mutex<HashMap<String, ThreeWayPlan>>,
}

static RUNTIME: OnceLock<Arc<AppRuntime>> = OnceLock::new();

pub(crate) fn get_runtime() -> Result<Arc<AppRuntime>> {
    RUNTIME
        .get()
        .cloned()
        .ok_or_else(|| anyhow!("TeleVault core is not initialized; call init_core() first"))
}

pub(crate) async fn init_runtime(app_data_dir: String) -> Result<(bool, bool, bool)> {
    if let Some(existing) = RUNTIME.get() {
        let has_creds = existing.mtproto.load_api_credentials()?.is_some();
        let auth = if has_creds {
            existing.mtproto.is_authorized().await.unwrap_or(false)
        } else {
            false
        };
        return Ok((!existing.repo.is_unlocked(), has_creds, auth));
    }

    let _ = tracing_subscriber::fmt()
        .with_env_filter("core_rust=info")
        .try_init();

    let base = PathBuf::from(&app_data_dir);
    let db_path = base.join("televault.db");
    let staging_dir = base.join("staging");

    let repo = DatabaseRepo::open(&db_path)?;
    repo.unlock_with_dpapi()?;

    let mtproto = Arc::new(MtprotoService::new(repo.clone()));
    let transfers = Arc::new(TransferQueueManager::new(
        repo.clone(),
        Arc::clone(&mtproto),
        staging_dir,
    ));
    let provider: Arc<dyn RemoteByteProvider> = mtproto.clone();
    let server = AsyncMutex::new(LoopbackServerHandle::new(repo.clone(), Some(provider)));

    let rt = Arc::new(AppRuntime {
        repo,
        mtproto,
        transfers,
        server,
        pending_sync_plans: Mutex::new(HashMap::new()),
    });

    let _ = RUNTIME.set(Arc::clone(&rt));
    let has_creds = rt.mtproto.load_api_credentials()?.is_some();
    let session_authenticated = if has_creds {
        rt.mtproto.is_authorized().await.unwrap_or(false)
    } else {
        false
    };

    Ok((!rt.repo.is_unlocked(), has_creds, session_authenticated))
}
