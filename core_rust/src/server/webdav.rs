use crate::db::repo::DriveEntryRecord;
use crate::server::media_stream::parse_byte_range;
use crate::server::router::ServerSharedState;
use axum::{
    body::Body,
    extract::{Path, Request, State},
    http::{header, HeaderMap, Method, StatusCode},
    response::{IntoResponse, Response},
    routing::any,
    Router,
};
use chrono::{DateTime, Utc};
use quick_xml::escape::escape;
use std::fmt::Write as _;

pub fn routes() -> Router<ServerSharedState> {
    Router::new()
        .route("/dav/:token", any(handle_dav_root))
        .route("/dav/:token/", any(handle_dav_root))
        .route("/dav/:token/TeleVault", any(handle_dav_named_root))
        .route("/dav/:token/TeleVault/", any(handle_dav_named_root))
        .route("/dav/:token/TeleVault/*path", any(handle_dav_named_path))
        .route("/dav/:token/*path", any(handle_dav_path))
}

async fn handle_dav_root(
    State(state): State<ServerSharedState>,
    Path(token): Path<String>,
    req: Request,
) -> Response {
    let base_href = format!("/dav/{token}");
    dispatch_webdav(state, token, base_href, String::new(), req).await
}

async fn handle_dav_path(
    State(state): State<ServerSharedState>,
    Path((token, path)): Path<(String, String)>,
    req: Request,
) -> Response {
    let base_href = format!("/dav/{token}");
    dispatch_webdav(state, token, base_href, path, req).await
}

async fn handle_dav_named_root(
    State(state): State<ServerSharedState>,
    Path(token): Path<String>,
    req: Request,
) -> Response {
    let base_href = format!("/dav/{token}/TeleVault");
    dispatch_webdav(state, token, base_href, String::new(), req).await
}

async fn handle_dav_named_path(
    State(state): State<ServerSharedState>,
    Path((token, path)): Path<(String, String)>,
    req: Request,
) -> Response {
    let base_href = format!("/dav/{token}/TeleVault");
    dispatch_webdav(state, token, base_href, path, req).await
}

async fn dispatch_webdav(
    state: ServerSharedState,
    token: String,
    base_href: String,
    rel_path: String,
    req: Request,
) -> Response {
    let settings = state.settings.read().unwrap().clone();
    if !settings.webdav_enabled {
        return (StatusCode::SERVICE_UNAVAILABLE, "WebDAV server is disabled").into_response();
    }
    if !state.verify_token(&token) {
        return (StatusCode::UNAUTHORIZED, "Invalid WebDAV capability token").into_response();
    }

    let method = req.method().clone();
    let headers = req.headers().clone();

    match method.as_str() {
        "OPTIONS" => Response::builder()
            .status(StatusCode::OK)
            .header("DAV", "1, 2")
            .header(
                header::ALLOW,
                if settings.webdav_writable {
                    "OPTIONS, PROPFIND, GET, HEAD, PUT, DELETE, MKCOL, MOVE, COPY"
                } else {
                    "OPTIONS, PROPFIND, GET, HEAD"
                },
            )
            .header("MS-Author-Via", "DAV")
            .body(Body::empty())
            .unwrap(),

        "PROPFIND" => handle_propfind(&state, &base_href, &rel_path, &headers),

        "GET" | "HEAD" => handle_get_head(&state, &rel_path, method == Method::HEAD, &headers).await,

        "PUT" | "DELETE" | "MKCOL" | "MOVE" | "COPY" | "PROPPATCH" | "LOCK" | "UNLOCK" => {
            if !settings.webdav_writable {
                return (
                    StatusCode::FORBIDDEN,
                    "WebDAV is in read-only safety mode; enable write mode in TeleVault settings",
                )
                    .into_response();
            }
            match method.as_str() {
                "MKCOL" => handle_mkcol(&state, &rel_path),
                "DELETE" => handle_delete(&state, &rel_path),
                _ => (StatusCode::NOT_IMPLEMENTED, "Write operation queued via TeleVault").into_response(),
            }
        }

        _ => (StatusCode::METHOD_NOT_ALLOWED, "Unsupported WebDAV method").into_response(),
    }
}

fn sanitize_dav_segment(title: &str) -> String {
    let cleaned: String = title
        .chars()
        .map(|c| match c {
            '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*' => '_',
            c if c.is_control() => '_',
            _ => c,
        })
        .collect();
    cleaned.trim().trim_end_matches(['.', ' ']).to_string()
}

fn root_dav_segment(
    root: &crate::db::repo::DriveRootRecord,
    all_roots: &[crate::db::repo::DriveRootRecord],
) -> String {
    let candidate = sanitize_dav_segment(&root.title);
    if candidate.is_empty() {
        return root.id.clone();
    }
    let dup_count = all_roots
        .iter()
        .filter(|r| sanitize_dav_segment(&r.title).eq_ignore_ascii_case(&candidate))
        .count();
    if dup_count > 1 {
        root.id.clone()
    } else {
        candidate
    }
}

fn resolve_root_by_segment(
    repo: &crate::db::repo::DatabaseRepo,
    segment: &str,
) -> Option<crate::db::repo::DriveRootRecord> {
    if let Ok(Some(r)) = repo.get_root(segment) {
        return Some(r);
    }
    let roots = repo.list_roots().ok()?;
    roots
        .iter()
        .find(|r| {
            r.id == segment
                || r.title == segment
                || root_dav_segment(r, &roots) == segment
        })
        .cloned()
}

fn handle_propfind(
    state: &ServerSharedState,
    base_href: &str,
    rel_path: &str,
    headers: &HeaderMap,
) -> Response {
    let depth = headers
        .get("Depth")
        .and_then(|v| v.to_str().ok())
        .unwrap_or("1");
    let clean = rel_path.trim_matches('/');

    let mut xml = String::from(r#"<?xml version="1.0" encoding="utf-8"?><D:multistatus xmlns:D="DAV:">"#);

    if clean.is_empty() {
        append_collection_response(&mut xml, &format!("{base_href}/"), "TeleVault");
        if depth != "0" {
            if let Ok(roots) = state.repo.list_roots() {
                for r in &roots {
                    let seg = root_dav_segment(r, &roots);
                    let href = format!("{base_href}/{}/", url_encode_segment(&seg));
                    append_collection_response(&mut xml, &href, &r.title);
                }
            }
        }
    } else {
        let mut parts = clean.splitn(2, '/');
        let root_seg = parts.next().unwrap_or_default();
        let sub_path = parts.next().unwrap_or("");

        let Some(root) = resolve_root_by_segment(&state.repo, root_seg) else {
            return (StatusCode::NOT_FOUND, "Drive root not found").into_response();
        };
        let root_id = root.id.as_str();

        if sub_path.is_empty() {
            append_collection_response(
                &mut xml,
                &format!("{base_href}/{}/", url_encode_segment(root_seg)),
                &root.title,
            );
            if depth != "0" {
                if let Ok((_, entries)) = state.repo.list_folder_paged(root_id, None, 0, 5000, None) {
                    for e in entries {
                        let href = format!(
                            "{base_href}/{}/{}{}",
                            url_encode_segment(root_seg),
                            url_encode_segment(&e.name),
                            if e.is_dir { "/" } else { "" }
                        );
                        append_entry_response(&mut xml, &href, &e);
                    }
                }
            }
        } else {
            match state.repo.resolve_entry_by_path(root_id, sub_path) {
                Ok(Some(entry)) => {
                    let encoded_sub = sub_path
                        .split('/')
                        .map(url_encode_segment)
                        .collect::<Vec<_>>()
                        .join("/");
                    let self_href = format!(
                        "{base_href}/{}/{}{}",
                        url_encode_segment(root_seg),
                        encoded_sub,
                        if entry.is_dir { "/" } else { "" }
                    );
                    append_entry_response(&mut xml, &self_href, &entry);
                    if entry.is_dir && depth != "0" {
                        if let Ok((_, children)) =
                            state.repo.list_folder_paged(root_id, Some(&entry.id), 0, 5000, None)
                        {
                            for child in children {
                                let child_href =
                                    format!("{self_href}{}{}", url_encode_segment(&child.name), if child.is_dir { "/" } else { "" });
                                append_entry_response(&mut xml, &child_href, &child);
                            }
                        }
                    }
                }
                _ => return (StatusCode::NOT_FOUND, "Path not found").into_response(),
            }
        }
    }

    xml.push_str("</D:multistatus>");
    Response::builder()
        .status(StatusCode::MULTI_STATUS)
        .header(header::CONTENT_TYPE, "application/xml; charset=utf-8")
        .body(Body::from(xml))
        .unwrap()
}

async fn handle_get_head(
    state: &ServerSharedState,
    rel_path: &str,
    head_only: bool,
    headers: &HeaderMap,
) -> Response {
    let clean = rel_path.trim_matches('/');
    let mut parts = clean.splitn(2, '/');
    let root_seg = parts.next().unwrap_or_default();
    let sub_path = parts.next().unwrap_or("");
    if root_seg.is_empty() || sub_path.is_empty() {
        return (StatusCode::BAD_REQUEST, "Cannot GET a directory").into_response();
    }
    let Some(root) = resolve_root_by_segment(&state.repo, root_seg) else {
        return (StatusCode::NOT_FOUND, "Drive root not found").into_response();
    };

    let Ok(Some(entry)) = state.repo.resolve_entry_by_path(&root.id, sub_path) else {
        return (StatusCode::NOT_FOUND, "File not found").into_response();
    };
    if entry.is_dir {
        return (StatusCode::BAD_REQUEST, "Cannot GET a directory").into_response();
    }

    if head_only {
        return Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, entry.mime_type)
            .header(header::CONTENT_LENGTH, entry.size_bytes.to_string())
            .header(header::ACCEPT_RANGES, "bytes")
            .body(Body::empty())
            .unwrap();
    }

    let Some(provider) = &state.byte_provider else {
        return (StatusCode::SERVICE_UNAVAILABLE, "MTProto provider offline").into_response();
    };
    if entry.size_bytes == 0 {
        return Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, entry.mime_type)
            .header(header::CONTENT_LENGTH, "0")
            .body(Body::empty())
            .unwrap();
    }

    let range_hdr = headers.get(header::RANGE).and_then(|v| v.to_str().ok());
    let (is_partial, start, end) = match range_hdr {
        Some(hdr) => match parse_byte_range(Some(hdr), entry.size_bytes) {
            Some((s, e)) => (true, s, e.min(s.saturating_add(8 * 1024 * 1024 - 1))),
            None => return (StatusCode::RANGE_NOT_SATISFIABLE, "").into_response(),
        },
        None => (false, 0, entry.size_bytes - 1),
    };

    match provider.read_entry_range(&entry.id, start, end).await {
        Ok(bytes) => {
            let status = if is_partial {
                StatusCode::PARTIAL_CONTENT
            } else {
                StatusCode::OK
            };
            Response::builder()
                .status(status)
                .header(header::CONTENT_TYPE, entry.mime_type)
                .header(header::CONTENT_LENGTH, bytes.len().to_string())
                .header(header::ACCEPT_RANGES, "bytes")
                .body(Body::from(bytes))
                .unwrap()
        }
        Err(e) => (StatusCode::BAD_GATEWAY, e.to_string()).into_response(),
    }
}

fn handle_mkcol(state: &ServerSharedState, rel_path: &str) -> Response {
    let clean = rel_path.trim_matches('/');
    let mut parts = clean.splitn(2, '/');
    let Some(root_seg) = parts.next() else {
        return (StatusCode::BAD_REQUEST, "Missing root").into_response();
    };
    let Some(root) = resolve_root_by_segment(&state.repo, root_seg) else {
        return (StatusCode::NOT_FOUND, "Drive root not found").into_response();
    };
    let root_id = root.id.as_str();
    let Some(sub_path) = parts.next() else {
        return (StatusCode::FORBIDDEN, "Cannot create root via MKCOL").into_response();
    };
    let (parent_path, dir_name) = match sub_path.rsplit_once('/') {
        Some((p, n)) => (Some(p), n),
        None => (None, sub_path),
    };
    let parent_id = match parent_path {
        Some(p) => match state.repo.resolve_entry_by_path(root_id, p) {
            Ok(Some(e)) if e.is_dir => Some(e.id),
            _ => return (StatusCode::CONFLICT, "Parent folder does not exist").into_response(),
        },
        None => None,
    };
    let now = Utc::now().timestamp();
    let rec = DriveEntryRecord {
        id: uuid::Uuid::new_v4().to_string(),
        root_id: root_id.to_string(),
        parent_id,
        name: dir_name.to_string(),
        is_dir: true,
        size_bytes: 0,
        mime_type: "inode/directory".into(),
        sha256_hex: None,
        modified_unix: now,
        created_unix: now,
        vault_id: None,
        is_chunked: false,
        chunk_count: 1,
        chunk_manifest_json: None,
        telegram_msg_id: None,
        telegram_file_id: None,
        has_thumbnail: false,
        is_starred: false,
        trashed_at: None,
    };
    match state.repo.insert_entry(&rec) {
        Ok(()) => StatusCode::CREATED.into_response(),
        Err(e) => (StatusCode::INTERNAL_SERVER_ERROR, e.to_string()).into_response(),
    }
}

fn handle_delete(state: &ServerSharedState, rel_path: &str) -> Response {
    let clean = rel_path.trim_matches('/');
    let mut parts = clean.splitn(2, '/');
    let (Some(root_seg), Some(sub_path)) = (parts.next(), parts.next()) else {
        return (StatusCode::FORBIDDEN, "Cannot delete drive root via WebDAV").into_response();
    };
    let Some(root) = resolve_root_by_segment(&state.repo, root_seg) else {
        return (StatusCode::NOT_FOUND, "Drive root not found").into_response();
    };
    match state.repo.resolve_entry_by_path(&root.id, sub_path) {
        Ok(Some(e)) => match state.repo.delete_entry(&e.id) {
            Ok(()) => StatusCode::NO_CONTENT.into_response(),
            Err(err) => (StatusCode::INTERNAL_SERVER_ERROR, err.to_string()).into_response(),
        },
        Ok(None) => StatusCode::NOT_FOUND.into_response(),
        Err(err) => (StatusCode::INTERNAL_SERVER_ERROR, err.to_string()).into_response(),
    }
}

fn append_collection_response(xml: &mut String, href: &str, display_name: &str) {
    let _ = write!(
        xml,
        "<D:response><D:href>{}</D:href><D:propstat><D:prop>\
         <D:displayname>{}</D:displayname>\
         <D:resourcetype><D:collection/></D:resourcetype>\
         </D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>",
        escape(href),
        escape(display_name)
    );
}

fn append_entry_response(xml: &mut String, href: &str, entry: &DriveEntryRecord) {
    let mod_http = DateTime::<Utc>::from_timestamp(entry.modified_unix, 0)
        .unwrap_or_else(Utc::now)
        .format("%a, %d %b %Y %H:%M:%S GMT")
        .to_string();
    if entry.is_dir {
        let _ = write!(
            xml,
            "<D:response><D:href>{}</D:href><D:propstat><D:prop>\
             <D:displayname>{}</D:displayname>\
             <D:getlastmodified>{}</D:getlastmodified>\
             <D:resourcetype><D:collection/></D:resourcetype>\
             </D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>",
            escape(href),
            escape(&entry.name),
            escape(&mod_http)
        );
    } else {
        let _ = write!(
            xml,
            "<D:response><D:href>{}</D:href><D:propstat><D:prop>\
             <D:displayname>{}</D:displayname>\
             <D:getcontentlength>{}</D:getcontentlength>\
             <D:getcontenttype>{}</D:getcontenttype>\
             <D:getlastmodified>{}</D:getlastmodified>\
             <D:resourcetype/>\
             </D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>",
            escape(href),
            escape(&entry.name),
            entry.size_bytes,
            escape(&entry.mime_type),
            escape(&mod_http)
        );
    }
}

fn url_encode_segment(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char);
            }
            _ => {
                let _ = write!(out, "%{b:02X}");
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::repo::DatabaseRepo;
    use crate::server::router::build_router;
    use axum::body::Body;
    use axum::http::Request;
    use tower::ServiceExt;

    #[tokio::test]
    async fn webdav_rejects_bad_token_and_blocks_writes_when_readonly() {
        let repo = DatabaseRepo::open_in_memory().unwrap();
        let state = ServerSharedState::new(repo, None);
        state.settings.write().unwrap().webdav_enabled = true;
        let token = state
            .active_token_plaintext
            .read()
            .unwrap()
            .clone()
            .unwrap();
        let app = build_router(state);

        // Unauthorized token rejected
        let bad_req = Request::builder()
            .method("PROPFIND")
            .uri("/dav/invalid-token/")
            .body(Body::empty())
            .unwrap();
        let resp = app.clone().oneshot(bad_req).await.unwrap();
        assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);

        // Read-only PROPFIND succeeds with 207 Multi-Status (both /dav/<token>/ and /dav/<token>/TeleVault/)
        let ok_req = Request::builder()
            .method("PROPFIND")
            .uri(format!("/dav/{token}/"))
            .body(Body::empty())
            .unwrap();
        let resp = app.clone().oneshot(ok_req).await.unwrap();
        assert_eq!(resp.status(), StatusCode::MULTI_STATUS);

        let named_req = Request::builder()
            .method("PROPFIND")
            .uri(format!("/dav/{token}/TeleVault/"))
            .body(Body::empty())
            .unwrap();
        let resp_named = app.clone().oneshot(named_req).await.unwrap();
        assert_eq!(resp_named.status(), StatusCode::MULTI_STATUS);

        // Write method blocked while webdav_writable = false
        let write_req = Request::builder()
            .method("MKCOL")
            .uri(format!("/dav/{token}/saved_messages/testdir"))
            .body(Body::empty())
            .unwrap();
        let resp = app.oneshot(write_req).await.unwrap();
        assert_eq!(resp.status(), StatusCode::FORBIDDEN);
    }
}
