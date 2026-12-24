use anyhow::{anyhow, Context, Result};
use serde::{Deserialize, Serialize};
use std::path::Path;
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "PascalCase")]
pub enum ElevateActionKind {
    EnableWebClientService,
    ConfigureLoopbackFirewall,
    RegisterExplorerContextMenu,
    UnregisterExplorerContextMenu,
    QueryAdminStatus,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ElevatePayload {
    pub port: u16,
    pub web_client_max_file_size_bytes: u64,
    pub tele_vault_exe_path: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ElevateRequest {
    pub request_id: String,
    pub action: ElevateActionKind,
    pub payload: ElevatePayload,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AdminStatusSnapshot {
    pub web_client_running: bool,
    pub web_client_start_mode: String,
    pub web_client_max_file_size_bytes: u64,
    pub firewall_rule_present: bool,
    pub context_menu_registered: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ElevateResponse {
    pub request_id: String,
    pub success: bool,
    pub error_code: Option<String>,
    pub message: String,
    pub status: Option<AdminStatusSnapshot>,
}

/// Executes an administrative action exclusively via `ElevateWorker.exe` using
/// Win32 `ShellExecuteExW` (`runas`) and a single-use Named Pipe (`\\.\pipe\TeleVaultElevate_<nonce>`).
/// Never spawns `cmd.exe`, `powershell.exe`, or drops executables in `%TEMP%`.
#[cfg(windows)]
pub fn invoke_elevate_worker(
    worker_exe: &Path,
    action: ElevateActionKind,
    payload: ElevatePayload,
) -> Result<ElevateResponse> {
    use std::ffi::OsStr;
    use std::io::{Read, Write};
    use std::os::windows::ffi::OsStrExt;
    use std::os::windows::io::FromRawHandle;
    use windows::core::PCWSTR;
    use windows::Win32::Foundation::{CloseHandle, ERROR_CANCELLED, HANDLE, INVALID_HANDLE_VALUE};
    use windows::Win32::Storage::FileSystem::PIPE_ACCESS_DUPLEX;
    use windows::Win32::System::Pipes::{
        ConnectNamedPipe, CreateNamedPipeW, PIPE_READMODE_BYTE, PIPE_TYPE_BYTE, PIPE_WAIT,
    };
    use windows::Win32::UI::Shell::{ShellExecuteExW, SEE_MASK_NOCLOSEPROCESS, SHELLEXECUTEINFOW};
    use windows::Win32::UI::WindowsAndMessaging::SW_HIDE;

    if !worker_exe.exists() {
        return Err(anyhow!(
            "ElevateWorker.exe not found beside TeleVault binary at {}",
            worker_exe.display()
        ));
    }

    let nonce = Uuid::new_v4().simple().to_string();
    let pipe_short = format!("TeleVaultElevate_{nonce}");
    let pipe_full = format!(r"\\.\pipe\{pipe_short}");

    let pipe_wide: Vec<u16> = OsStr::new(&pipe_full)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();

    let pipe_handle: HANDLE = unsafe {
        CreateNamedPipeW(
            PCWSTR(pipe_wide.as_ptr()),
            PIPE_ACCESS_DUPLEX,
            PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT,
            1,
            64 * 1024,
            64 * 1024,
            5_000,
            None,
        )
    };
    if pipe_handle == INVALID_HANDLE_VALUE {
        return Err(anyhow!("CreateNamedPipeW failed"));
    }

    let verb_wide: Vec<u16> = OsStr::new("runas")
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let file_wide: Vec<u16> = worker_exe
        .as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let params_str = format!("--pipe {pipe_short}");
    let params_wide: Vec<u16> = OsStr::new(&params_str)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();

    let mut sei = SHELLEXECUTEINFOW {
        cbSize: std::mem::size_of::<SHELLEXECUTEINFOW>() as u32,
        fMask: SEE_MASK_NOCLOSEPROCESS,
        lpVerb: PCWSTR(verb_wide.as_ptr()),
        lpFile: PCWSTR(file_wide.as_ptr()),
        lpParameters: PCWSTR(params_wide.as_ptr()),
        nShow: SW_HIDE.0,
        ..Default::default()
    };

    let launched = unsafe { ShellExecuteExW(&mut sei) };
    if let Err(err) = launched {
        unsafe {
            let _ = CloseHandle(pipe_handle);
        }
        if err.code() == ERROR_CANCELLED.to_hresult() {
            return Err(anyhow!("UAC elevation cancelled by user"));
        }
        return Err(anyhow!("ShellExecuteExW(runas) failed: {err}"));
    }

    if !sei.hProcess.is_invalid() {
        unsafe {
            let _ = CloseHandle(sei.hProcess);
        }
    }

    // Wait for ElevateWorker.exe to connect to the named pipe
    let connected = unsafe { ConnectNamedPipe(pipe_handle, None) };
    if let Err(err) = connected {
        // ERROR_PIPE_CONNECTED (535) means client connected before ConnectNamedPipe was called
        if err.code().0 as u32 != 0x8007_0217 {
            unsafe {
                let _ = CloseHandle(pipe_handle);
            }
            return Err(anyhow!("ConnectNamedPipe failed: {err}"));
        }
    }

    let mut pipe_file = unsafe { std::fs::File::from_raw_handle(pipe_handle.0 as _) };
    let req = ElevateRequest {
        request_id: Uuid::new_v4().to_string(),
        action,
        payload,
    };
    let req_bytes = serde_json::to_vec(&req)?;
    let len_prefix = (req_bytes.len() as u32).to_le_bytes();
    pipe_file.write_all(&len_prefix)?;
    pipe_file.write_all(&req_bytes)?;
    pipe_file.flush()?;

    let mut resp_len_buf = [0u8; 4];
    pipe_file
        .read_exact(&mut resp_len_buf)
        .context("failed reading ElevateResponse length")?;
    let resp_len = u32::from_le_bytes(resp_len_buf) as usize;
    if resp_len == 0 || resp_len > 1024 * 1024 {
        return Err(anyhow!("invalid ElevateResponse frame length: {resp_len}"));
    }
    let mut resp_buf = vec![0u8; resp_len];
    pipe_file
        .read_exact(&mut resp_buf)
        .context("failed reading ElevateResponse body")?;

    let resp: ElevateResponse = serde_json::from_slice(&resp_buf)?;
    Ok(resp)
}

#[cfg(not(windows))]
pub fn invoke_elevate_worker(
    _worker_exe: &Path,
    _action: ElevateActionKind,
    _payload: ElevatePayload,
) -> Result<ElevateResponse> {
    Err(anyhow!("Windows elevation helper is only supported on Windows"))
}

/// Mounts the loopback WebDAV URL as a drive letter (e.g. `T:`) in the
/// **standard-user logon session** via Win32 `WNetAddConnection2W` so File Explorer
/// immediately sees the drive without UAC split-token isolation issues.
#[cfg(windows)]
pub fn mount_webdav_drive_user_session(drive_letter: &str, webdav_url: &str) -> Result<()> {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use windows::core::PWSTR;
    use windows::Win32::Foundation::WIN32_ERROR;
    use windows::Win32::NetworkManagement::WNet::{
        WNetAddConnection2W, NETRESOURCEW, NET_CONNECT_FLAGS, RESOURCETYPE_DISK,
    };

    let local_name = normalize_drive_letter(drive_letter)?;
    let mut local_wide: Vec<u16> = OsStr::new(&local_name)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let mut remote_wide: Vec<u16> = OsStr::new(webdav_url)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();

    let mut nr = NETRESOURCEW {
        dwType: RESOURCETYPE_DISK,
        lpLocalName: PWSTR(local_wide.as_mut_ptr()),
        lpRemoteName: PWSTR(remote_wide.as_mut_ptr()),
        ..Default::default()
    };

    let rc = unsafe { WNetAddConnection2W(&mut nr, None, None, NET_CONNECT_FLAGS(0)) };
    if rc != WIN32_ERROR(0) {
        return Err(anyhow!(
            "WNetAddConnection2W failed with Win32 error {rc:?} (ensure Windows WebClient service is running)"
        ));
    }
    Ok(())
}

/// Unmounts a WebDAV drive letter in the standard-user logon session via `WNetCancelConnection2W`.
#[cfg(windows)]
pub fn unmount_webdav_drive_user_session(drive_letter: &str) -> Result<()> {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use windows::core::PCWSTR;
    use windows::Win32::Foundation::WIN32_ERROR;
    use windows::Win32::NetworkManagement::WNet::{WNetCancelConnection2W, NET_CONNECT_FLAGS};

    let local_name = normalize_drive_letter(drive_letter)?;
    let local_wide: Vec<u16> = OsStr::new(&local_name)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let rc = unsafe { WNetCancelConnection2W(PCWSTR(local_wide.as_ptr()), NET_CONNECT_FLAGS(0), true) };
    if rc != WIN32_ERROR(0) {
        return Err(anyhow!(
            "WNetCancelConnection2W failed with Win32 error {rc:?}"
        ));
    }
    Ok(())
}

pub fn normalize_drive_letter(drive_letter: &str) -> Result<String> {
    let trimmed = drive_letter.trim().trim_end_matches('\\').trim_end_matches(':');
    if trimmed.len() != 1 || !trimmed.chars().all(|c| c.is_ascii_alphabetic()) {
        return Err(anyhow!("drive letter must be a single ASCII letter like 'T:'"));
    }
    Ok(format!("{}:", trimmed.to_ascii_uppercase()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_drive_letters() {
        assert_eq!(normalize_drive_letter("t").unwrap(), "T:");
        assert_eq!(normalize_drive_letter("T:").unwrap(), "T:");
        assert_eq!(normalize_drive_letter("t:\\").unwrap(), "T:");
        assert!(normalize_drive_letter("TV").is_err());
    }
}
