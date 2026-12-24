use crate::server::router::ServerSharedState;
use axum::{
    extract::{Path, Query, State},
    http::{header, HeaderMap, StatusCode},
    response::{IntoResponse, Response},
    routing::get,
    Json, Router,
};
use serde::Deserialize;
use serde_json::json;

pub fn routes() -> Router<ServerSharedState> {
    Router::new()
        .route("/api/v1/health", get(health))
        .route("/api/v1/openapi.json", get(openapi_spec))
        .route("/api/v1/roots", get(list_roots))
        .route("/api/v1/roots/:root_id/entries", get(list_entries))
}

#[derive(Deserialize)]
struct EntriesQuery {
    parent_id: Option<String>,
    offset: Option<u32>,
    limit: Option<u32>,
    q: Option<String>,
}

fn check_api_auth(state: &ServerSharedState, headers: &HeaderMap) -> Result<(), Response> {
    let settings = state.settings.read().unwrap();
    if !settings.api_enabled {
        return Err((StatusCode::SERVICE_UNAVAILABLE, "Local REST API is disabled").into_response());
    }
    let bearer = headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.strip_prefix("Bearer "))
        .unwrap_or("");
    if !state.verify_token(bearer) {
        return Err((StatusCode::UNAUTHORIZED, "Invalid Bearer capability token").into_response());
    }
    Ok(())
}

async fn health(State(state): State<ServerSharedState>) -> impl IntoResponse {
    let settings = state.settings.read().unwrap().clone();
    Json(json!({
        "service": "TeleVault Loopback Server",
        "bind": "127.0.0.1",
        "webdavEnabled": settings.webdav_enabled,
        "webdavWritable": settings.webdav_writable,
        "apiEnabled": settings.api_enabled
    }))
}

async fn openapi_spec() -> impl IntoResponse {
    Json(json!({
        "openapi": "3.1.0",
        "info": { "title": "TeleVault Local Loopback API", "version": "0.1.0" },
        "servers": [{ "url": "http://127.0.0.1:8551" }],
        "paths": {
            "/api/v1/health": { "get": { "summary": "Loopback health check" } },
            "/api/v1/roots": { "get": { "summary": "List Saved Messages and Channel roots" } },
            "/api/v1/roots/{root_id}/entries": { "get": { "summary": "List paged virtual folder entries" } }
        }
    }))
}

async fn list_roots(State(state): State<ServerSharedState>, headers: HeaderMap) -> Response {
    if let Err(resp) = check_api_auth(&state, &headers) {
        return resp;
    }
    match state.repo.list_roots() {
        Ok(roots) => Json(roots).into_response(),
        Err(e) => (StatusCode::INTERNAL_SERVER_ERROR, e.to_string()).into_response(),
    }
}

async fn list_entries(
    State(state): State<ServerSharedState>,
    Path(root_id): Path<String>,
    Query(q): Query<EntriesQuery>,
    headers: HeaderMap,
) -> Response {
    if let Err(resp) = check_api_auth(&state, &headers) {
        return resp;
    }
    match state.repo.list_folder_paged(
        &root_id,
        q.parent_id.as_deref(),
        q.offset.unwrap_or(0),
        q.limit.unwrap_or(100).min(1000),
        q.q.as_deref(),
    ) {
        Ok((total, items)) => Json(json!({ "total": total, "items": items })).into_response(),
        Err(e) => (StatusCode::INTERNAL_SERVER_ERROR, e.to_string()).into_response(),
    }
}
