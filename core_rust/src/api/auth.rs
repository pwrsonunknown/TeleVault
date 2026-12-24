use crate::api::types::{ApiCredsPreviewDto, AuthPromptState, AuthUserDto, QrLoginEvent};
use crate::frb_generated::StreamSink;
use crate::mtproto::client::{
    load_dev_env_local_credentials, AuthenticatedUserInfo, QrStep,
};
use crate::runtime::get_runtime;
use anyhow::Result;
use std::time::Duration;

fn map_user(u: AuthenticatedUserInfo) -> AuthUserDto {
    AuthUserDto {
        id: u.id,
        first_name: u.first_name,
        username: u.username,
        phone: u.phone,
    }
}

pub async fn get_api_creds_preview() -> Result<ApiCredsPreviewDto> {
    let rt = get_runtime()?;
    let env_creds = load_dev_env_local_credentials();
    let stored = rt.mtproto.load_api_credentials()?;
    Ok(ApiCredsPreviewDto {
        configured: stored.is_some(),
        api_id_hint: stored.map(|c| c.api_id),
        from_env_local: env_creds.is_some(),
    })
}

pub async fn save_api_credentials(api_id: i32, api_hash: String) -> Result<()> {
    let rt = get_runtime()?;
    rt.mtproto.save_api_credentials(api_id, &api_hash).await
}

pub async fn start_phone_login(phone: String) -> Result<AuthPromptState> {
    let rt = get_runtime()?;
    let msg = rt.mtproto.start_phone_login(&phone).await?;
    Ok(AuthPromptState::CodeSent { message: msg })
}

pub async fn submit_login_code(code: String) -> Result<AuthPromptState> {
    let rt = get_runtime()?;
    match rt.mtproto.submit_login_code(&code).await? {
        Ok(u) => Ok(AuthPromptState::Authenticated(map_user(u))),
        Err(hint) => Ok(AuthPromptState::NeedPassword { hint }),
    }
}

pub async fn submit_2fa_password(password: String) -> Result<AuthUserDto> {
    let rt = get_runtime()?;
    let u = rt.mtproto.submit_2fa_password(&password).await?;
    Ok(map_user(u))
}

pub async fn start_qr_login(sink: StreamSink<QrLoginEvent>) -> Result<()> {
    let rt = get_runtime()?;
    loop {
        match rt.mtproto.poll_qr_login_step().await {
            Ok(QrStep::Token {
                qr_url,
                expires_unix,
            }) => {
                let _ = sink.add(QrLoginEvent::Token {
                    qr_url,
                    expires_unix,
                });
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
            Ok(QrStep::NeedPassword { hint }) => {
                let _ = sink.add(QrLoginEvent::NeedPassword { hint });
                break;
            }
            Ok(QrStep::Authenticated(u)) => {
                let _ = sink.add(QrLoginEvent::Authenticated(map_user(u)));
                break;
            }
            Err(e) => {
                let _ = sink.add(QrLoginEvent::Error(e.to_string()));
                break;
            }
        }
    }
    Ok(())
}

pub async fn logout() -> Result<()> {
    let rt = get_runtime()?;
    rt.mtproto.logout().await
}
