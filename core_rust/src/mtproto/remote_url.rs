use anyhow::{anyhow, Context, Result};
use futures::StreamExt;
use reqwest::header::{CONTENT_LENGTH, CONTENT_RANGE, RANGE};
use std::fs::{self, OpenOptions};
use std::io::{Seek, SeekFrom, Write};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

/// Downloads a user-specified HTTP/HTTPS URL into a staging file with:
/// - strict bounded maximum size check (`max_bytes`)
/// - resumable `Range` support when partial staging file exists
/// - cancellation flag checked on every chunk
/// - zero background or telemetry requests (invoked ONLY on explicit user Remote URL Upload)
pub async fn download_remote_url_resumable<F>(
    url: &str,
    staging_path: &Path,
    max_bytes: u64,
    cancel_flag: Arc<AtomicBool>,
    mut on_progress: F,
) -> Result<(u64, String)>
where
    F: FnMut(u64, u64),
{
    let parsed = reqwest::Url::parse(url).context("invalid remote URL")?;
    match parsed.scheme() {
        "http" | "https" => {}
        other => return Err(anyhow!("unsupported URL scheme: {other}")),
    }

    let client = reqwest::Client::builder()
        .no_proxy()
        .build()
        .context("failed to build HTTP client")?;

    let existing_len = if staging_path.exists() {
        fs::metadata(staging_path)?.len()
    } else {
        0
    };

    if let Some(parent) = staging_path.parent() {
        fs::create_dir_all(parent)?;
    }

    let mut req = client.get(parsed.clone());
    if existing_len > 0 {
        req = req.header(RANGE, format!("bytes={existing_len}-"));
    }

    let resp = req.send().await.context("remote URL request failed")?;
    let status = resp.status();

    let (mut file, mut written, total_expected) = if status == reqwest::StatusCode::PARTIAL_CONTENT {
        let total = parse_content_range_total(resp.headers().get(CONTENT_RANGE))
            .unwrap_or(existing_len + resp.content_length().unwrap_or(0));
        if total > max_bytes {
            return Err(anyhow!(
                "remote file size ({total} bytes) exceeds bounded limit ({max_bytes} bytes)"
            ));
        }
        let mut f = OpenOptions::new().write(true).open(staging_path)?;
        f.seek(SeekFrom::Start(existing_len))?;
        (f, existing_len, total)
    } else if status.is_success() {
        let total = resp.content_length().unwrap_or(0);
        if total > max_bytes {
            return Err(anyhow!(
                "remote file size ({total} bytes) exceeds bounded limit ({max_bytes} bytes)"
            ));
        }
        let f = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .open(staging_path)?;
        (f, 0u64, total)
    } else {
        return Err(anyhow!("remote server returned HTTP {status}"));
    };

    let filename = parsed
        .path_segments()
        .and_then(|mut segs| segs.next_back())
        .filter(|s| !s.is_empty())
        .unwrap_or("remote_upload.bin")
        .to_string();

    let mut stream = resp.bytes_stream();
    while let Some(chunk_res) = stream.next().await {
        if cancel_flag.load(Ordering::Relaxed) {
            return Err(anyhow!("remote URL download cancelled"));
        }
        let chunk = chunk_res.context("error reading remote stream")?;
        written += chunk.len() as u64;
        if written > max_bytes {
            let _ = fs::remove_file(staging_path);
            return Err(anyhow!(
                "remote stream exceeded bounded max size ({max_bytes} bytes)"
            ));
        }
        file.write_all(&chunk)?;
        on_progress(written, total_expected.max(written));
    }

    file.flush()?;
    Ok((written, filename))
}

fn parse_content_range_total(val: Option<&reqwest::header::HeaderValue>) -> Option<u64> {
    let s = val?.to_str().ok()?;
    let (_, total_part) = s.rsplit_once('/')?;
    if total_part == "*" {
        return None;
    }
    total_part.trim().parse().ok()
}

pub async fn probe_remote_content_length(url: &str) -> Result<Option<u64>> {
    let client = reqwest::Client::builder().no_proxy().build()?;
    let resp = client.head(url).send().await?;
    Ok(resp
        .headers()
        .get(CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.parse().ok()))
}
