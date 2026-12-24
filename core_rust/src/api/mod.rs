pub mod auth;
pub mod server;
pub mod storage;
pub mod sync;
pub mod system;
pub mod transfers;
pub mod types;
pub mod vault;

use crate::runtime::init_runtime;
use anyhow::Result;

/// Initializes TeleVault's Rust core, local SQLite metadata store, DPAPI master key,
/// MTProto client manager, durable transfer queue, and loopback server handle.
pub async fn init_core(app_data_dir: String) -> Result<types::CoreStatus> {
    let (db_locked, has_api_creds, session_authenticated) = init_runtime(app_data_dir).await?;
    Ok(types::CoreStatus {
        initialized: true,
        db_locked,
        has_api_creds,
        session_authenticated,
    })
}
