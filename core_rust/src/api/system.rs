use crate::runtime::get_runtime;
use crate::api::types::{ElevatedActionDto, WindowsIntegrationStatusDto};
use crate::win_uac::elevate::{
    invoke_elevate_worker, mount_webdav_drive_user_session, unmount_webdav_drive_user_session,
    ElevateActionKind, ElevatePayload,
};
use anyhow::{anyhow, Result};
use std::path::PathBuf;

fn locate_worker_exe() -> Result<PathBuf> {
    let exe = std::env::current_exe()?;
    let dir = exe
        .parent()
        .ok_or_else(|| anyhow!("cannot determine executable directory"))?;
    Ok(dir.join("ElevateWorker.exe"))
}

pub async fn run_elevated_action(
    action: ElevatedActionDto,
    port: u16,
) -> Result<WindowsIntegrationStatusDto> {
    let worker = locate_worker_exe()?;
    let exe_str = std::env::current_exe()?
        .to_string_lossy()
        .to_string();
    let kind = match action {
        ElevatedActionDto::EnableWebClientService => ElevateActionKind::EnableWebClientService,
        ElevatedActionDto::ConfigureLoopbackFirewall => {
            ElevateActionKind::ConfigureLoopbackFirewall
        }
        ElevatedActionDto::RegisterExplorerContextMenu => {
            ElevateActionKind::RegisterExplorerContextMenu
        }
        ElevatedActionDto::UnregisterExplorerContextMenu => {
            ElevateActionKind::UnregisterExplorerContextMenu
        }
        ElevatedActionDto::QueryAdminStatus => ElevateActionKind::QueryAdminStatus,
    };

    let resp = tokio::task::spawn_blocking(move || {
        invoke_elevate_worker(
            &worker,
            kind,
            ElevatePayload {
                port,
                web_client_max_file_size_bytes: 0xFFFF_FFFF,
                tele_vault_exe_path: Some(exe_str),
            },
        )
    })
    .await??;

    if !resp.success {
        return Err(anyhow!(resp.message));
    }

    let st = resp.status.unwrap_or(crate::win_uac::elevate::AdminStatusSnapshot {
        web_client_running: false,
        web_client_start_mode: "Unknown".into(),
        web_client_max_file_size_bytes: 0,
        firewall_rule_present: false,
        context_menu_registered: false,
    });

    Ok(WindowsIntegrationStatusDto {
        webclient_running: st.web_client_running,
        webclient_start_mode: st.web_client_start_mode,
        firewall_rule_present: st.firewall_rule_present,
        context_menu_registered: st.context_menu_registered,
        message: resp.message,
    })
}

pub async fn mount_webdav_drive(drive_letter: String) -> Result<String> {
    let rt = get_runtime()?;
    let srv = rt.server.lock().await;
    let settings = srv.state.settings.read().unwrap().clone();
    if !settings.webdav_enabled || !srv.is_running() {
        return Err(anyhow!("enable the 127.0.0.1 WebDAV server before mounting a drive letter"));
    }
    let port = srv.bound_port().unwrap_or(settings.port);
    let token = srv
        .state
        .active_token_plaintext
        .read()
        .unwrap()
        .clone()
        .ok_or_else(|| anyhow!("missing capability token"))?;
    let url = format!("http://127.0.0.1:{port}/dav/{token}/TeleVault/");
    drop(srv);

    tokio::task::spawn_blocking(move || mount_webdav_drive_user_session(&drive_letter, &url))
        .await??;
    Ok("Mounted TeleVault WebDAV drive in File Explorer".to_string())
}

pub async fn unmount_webdav_drive(drive_letter: String) -> Result<()> {
    tokio::task::spawn_blocking(move || unmount_webdav_drive_user_session(&drive_letter)).await?
}
