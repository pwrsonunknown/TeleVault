use crate::runtime::get_runtime;
use crate::api::types::{LoopbackServerConfigDto, LoopbackServerStatusDto};
use crate::server::router::LoopbackServerSettings;
use anyhow::Result;

pub async fn configure_loopback_server(
    config: LoopbackServerConfigDto,
) -> Result<LoopbackServerStatusDto> {
    let rt = get_runtime()?;
    let mut srv = rt.server.lock().await;
    let should_run = config.webdav_enabled || config.api_enabled;
    let settings = LoopbackServerSettings {
        webdav_enabled: config.webdav_enabled,
        webdav_writable: config.webdav_writable,
        api_enabled: config.api_enabled,
        port: if config.port < 1024 { 8551 } else { config.port },
    };

    let bound_port = if should_run {
        srv.start_or_rebind(settings.clone()).await?
    } else {
        srv.stop().await;
        settings.port
    };

    let token = srv.state.active_token_plaintext.read().unwrap().clone();
    let hash_prefix = srv
        .state
        .token_sha256
        .read()
        .unwrap()
        .chars()
        .take(12)
        .collect::<String>();

    Ok(LoopbackServerStatusDto {
        running: srv.is_running(),
        bind_addr: "127.0.0.1".to_string(),
        port: bound_port,
        webdav_url: if settings.webdav_enabled {
            token
                .as_ref()
                .map(|t| format!("http://127.0.0.1:{bound_port}/dav/{t}/TeleVault/"))
        } else {
            None
        },
        api_base_url: if settings.api_enabled {
            Some(format!("http://127.0.0.1:{bound_port}/api/v1"))
        } else {
            None
        },
        token_sha256_prefix: Some(hash_prefix),
    })
}

pub async fn rotate_capability_token() -> Result<String> {
    let rt = get_runtime()?;
    let srv = rt.server.lock().await;
    let (tok, _) = srv.state.rotate_token();
    Ok(tok)
}

pub async fn get_media_stream_url(entry_id: String) -> Result<String> {
    let rt = get_runtime()?;
    let mut srv = rt.server.lock().await;
    if !srv.is_running() {
        let current = srv.state.settings.read().unwrap().clone();
        srv.start_or_rebind(current).await?;
    }
    let port = srv.bound_port().unwrap_or(8551);
    let token = srv
        .state
        .active_token_plaintext
        .read()
        .unwrap()
        .clone()
        .unwrap_or_default();
    Ok(format!("http://127.0.0.1:{port}/stream/{token}/{entry_id}"))
}
