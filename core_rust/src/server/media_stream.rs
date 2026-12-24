use crate::server::router::ServerSharedState;
use axum::{
    body::Body,
    extract::{Path, State},
    http::{header, HeaderMap, Method, StatusCode},
    response::{IntoResponse, Response},
    routing::get,
    Router,
};
use futures::stream;
use std::sync::Arc;

pub fn routes() -> Router<ServerSharedState> {
    Router::new().route("/stream/:token/:entry_id", get(stream_media))
}

/// Parses an HTTP `Range: bytes=start-end` header into inclusive bounds.
pub fn parse_byte_range(range_header: Option<&str>, total_size: u64) -> Option<(u64, u64)> {
    if total_size == 0 {
        return None;
    }
    let raw = range_header?.trim();
    let spec = raw.strip_prefix("bytes=")?;
    let first = spec.split(',').next()?.trim();
    let (start_s, end_s) = first.split_once('-')?;

    if start_s.is_empty() {
        // Suffix byte range: bytes=-N
        let suffix: u64 = end_s.parse().ok()?;
        if suffix == 0 {
            return None;
        }
        let start = total_size.saturating_sub(suffix);
        return Some((start, total_size - 1));
    }

    let start: u64 = start_s.parse().ok()?;
    if start >= total_size {
        return None;
    }
    let end = if end_s.is_empty() {
        total_size - 1
    } else {
        end_s.parse::<u64>().ok()?.min(total_size - 1)
    };
    if end < start {
        return None;
    }
    Some((start, end))
}

fn resolved_mime_type(stored_mime: &str, name: &str) -> String {
    if !stored_mime.is_empty() && stored_mime != "application/octet-stream" {
        return stored_mime.to_string();
    }
    mime_guess::from_path(name)
        .first_or_octet_stream()
        .to_string()
}

async fn stream_media(
    State(state): State<ServerSharedState>,
    Path((token, entry_id)): Path<(String, String)>,
    method: Method,
    headers: HeaderMap,
) -> Response {
    if !state.verify_token(&token) {
        return (StatusCode::UNAUTHORIZED, "Invalid capability token").into_response();
    }

    let entry = match state.repo.get_entry(&entry_id) {
        Ok(Some(e)) if !e.is_dir => e,
        Ok(Some(_)) => return (StatusCode::BAD_REQUEST, "Cannot stream a directory").into_response(),
        Ok(None) => return (StatusCode::NOT_FOUND, "Entry not found").into_response(),
        Err(e) => return (StatusCode::INTERNAL_SERVER_ERROR, e.to_string()).into_response(),
    };

    let Some(provider) = &state.byte_provider else {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            "MTProto byte stream provider not connected",
        )
            .into_response();
    };

    let total = entry.size_bytes;
    let content_type = resolved_mime_type(&entry.mime_type, &entry.name);

    if total == 0 {
        return Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, content_type)
            .header(header::ACCEPT_RANGES, "bytes")
            .header(header::CONTENT_LENGTH, "0")
            .body(Body::empty())
            .unwrap();
    }

    let range_hdr = headers
        .get(header::RANGE)
        .and_then(|v| v.to_str().ok());

    if method == Method::HEAD {
        if let Some(hdr) = range_hdr {
            if let Some((s, e)) = parse_byte_range(Some(hdr), total) {
                return Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header(header::CONTENT_TYPE, content_type)
                    .header(header::ACCEPT_RANGES, "bytes")
                    .header(header::CONTENT_LENGTH, (e - s + 1).to_string())
                    .header(header::CONTENT_RANGE, format!("bytes {s}-{e}/{total}"))
                    .body(Body::empty())
                    .unwrap();
            }
            return Response::builder()
                .status(StatusCode::RANGE_NOT_SATISFIABLE)
                .header(header::CONTENT_RANGE, format!("bytes */{total}"))
                .body(Body::empty())
                .unwrap();
        }
        return Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, content_type)
            .header(header::ACCEPT_RANGES, "bytes")
            .header(header::CONTENT_LENGTH, total.to_string())
            .body(Body::empty())
            .unwrap();
    }

    if let Some(hdr) = range_hdr {
        let Some((start, requested_end)) = parse_byte_range(Some(hdr), total) else {
            return Response::builder()
                .status(StatusCode::RANGE_NOT_SATISFIABLE)
                .header(header::CONTENT_RANGE, format!("bytes */{total}"))
                .body(Body::empty())
                .unwrap();
        };
        // Cap single HTTP Range response to 4 MiB so video seek/scrub remains instant
        let end = requested_end.min(start.saturating_add(4 * 1024 * 1024 - 1));
        return match provider.read_entry_range(&entry_id, start, end).await {
            Ok(bytes) => {
                let len = bytes.len();
                Response::builder()
                    .status(StatusCode::PARTIAL_CONTENT)
                    .header(header::CONTENT_TYPE, content_type)
                    .header(header::ACCEPT_RANGES, "bytes")
                    .header(header::CONTENT_LENGTH, len.to_string())
                    .header(
                        header::CONTENT_RANGE,
                        format!("bytes {start}-{}/{total}", start + len as u64 - 1),
                    )
                    .body(Body::from(bytes))
                    .unwrap()
            }
            Err(e) => (StatusCode::BAD_GATEWAY, format!("Stream read failed: {e}")).into_response(),
        };
    }

    // Full un-ranged GET: stream entire object in 4 MiB chunks without truncating > 4 MiB files
    let provider = Arc::clone(provider);
    let entry_id_owned = entry_id.clone();
    let byte_stream = stream::try_unfold(0u64, move |cursor| {
        let provider = Arc::clone(&provider);
        let eid = entry_id_owned.clone();
        async move {
            if cursor >= total {
                return Ok::<_, std::io::Error>(None);
            }
            let chunk_end = (total - 1).min(cursor.saturating_add(4 * 1024 * 1024 - 1));
            let chunk = provider
                .read_entry_range(&eid, cursor, chunk_end)
                .await
                .map_err(std::io::Error::other)?;
            if chunk.is_empty() {
                return Ok(None);
            }
            let next_cursor = cursor + chunk.len() as u64;
            Ok(Some((axum::body::Bytes::from(chunk), next_cursor)))
        }
    });

    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, content_type)
        .header(header::ACCEPT_RANGES, "bytes")
        .header(header::CONTENT_LENGTH, total.to_string())
        .body(Body::from_stream(byte_stream))
        .unwrap()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_http_ranges_accurately() {
        assert_eq!(parse_byte_range(Some("bytes=0-99"), 1000), Some((0, 99)));
        assert_eq!(parse_byte_range(Some("bytes=500-"), 1000), Some((500, 999)));
        assert_eq!(parse_byte_range(Some("bytes=-100"), 1000), Some((900, 999)));
        assert_eq!(parse_byte_range(Some("bytes=1000-1010"), 1000), None);
    }
}
