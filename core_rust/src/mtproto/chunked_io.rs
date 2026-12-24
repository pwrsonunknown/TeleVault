use anyhow::{anyhow, Result};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

/// Telegram MTProto single-object hard cap (2,000,000,000 bytes ~ 2.00 GB).
pub const TELEGRAM_MAX_OBJECT_BYTES: u64 = 2_000_000_000;

/// Default slice size when chunking files larger than 2,000,000,000 bytes (1.90 GB).
pub const DEFAULT_CHUNK_BYTES: u64 = 1_900_000_000;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ByteSlicePlan {
    pub part_index: u32,
    pub total_parts: u32,
    pub offset: u64,
    pub len: u64,
}

/// Plans upload parts respecting Telegram's strict 2,000,000,000-byte per-object limit.
/// If `total_bytes > TELEGRAM_MAX_OBJECT_BYTES` and `allow_chunking == false`, fails closed.
pub fn plan_upload_parts(
    total_bytes: u64,
    chunk_limit: u64,
    allow_chunking: bool,
) -> Result<Vec<ByteSlicePlan>> {
    let effective_cap = chunk_limit.min(TELEGRAM_MAX_OBJECT_BYTES);
    if effective_cap == 0 {
        return Err(anyhow!("chunk limit must be > 0"));
    }

    if total_bytes > effective_cap && !allow_chunking {
        return Err(anyhow!(
            "file size ({total_bytes} bytes) exceeds Telegram's {TELEGRAM_MAX_OBJECT_BYTES}-byte limit and multi-part chunking is disabled"
        ));
    }

    if total_bytes == 0 {
        return Ok(vec![ByteSlicePlan {
            part_index: 0,
            total_parts: 1,
            offset: 0,
            len: 0,
        }]);
    }

    let total_parts = total_bytes.div_ceil(effective_cap) as u32;
    let mut parts = Vec::with_capacity(total_parts as usize);
    let mut offset = 0u64;
    for idx in 0..total_parts {
        let len = (total_bytes - offset).min(effective_cap);
        parts.push(ByteSlicePlan {
            part_index: idx,
            total_parts,
            offset,
            len,
        });
        offset += len;
    }
    Ok(parts)
}

/// Maps a global byte range `[start, end_inclusive]` across multi-part chunks
/// into per-part local byte ranges.
pub fn map_range_to_parts(
    part_sizes: &[u64],
    start: u64,
    end_inclusive: u64,
) -> Result<Vec<(usize, u64, u64)>> {
    if end_inclusive < start {
        return Err(anyhow!("invalid byte range: end < start"));
    }
    let mut out = Vec::new();
    let mut part_start = 0u64;
    for (idx, &size) in part_sizes.iter().enumerate() {
        let part_end = part_start + size;
        if size > 0 && end_inclusive >= part_start && start < part_end {
            let local_start = start.saturating_sub(part_start);
            let local_end = (end_inclusive - part_start).min(size - 1);
            out.push((idx, local_start, local_end));
        }
        part_start = part_end;
    }
    if out.is_empty() {
        return Err(anyhow!("requested byte range is out of bounds"));
    }
    Ok(out)
}

pub fn sha256_slice(data: &[u8]) -> String {
    let mut h = Sha256::new();
    h.update(data);
    hex::encode(h.finalize())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn enforces_2gb_limit_or_splits_into_parts() {
        let over = TELEGRAM_MAX_OBJECT_BYTES + 1024;
        assert!(plan_upload_parts(over, TELEGRAM_MAX_OBJECT_BYTES, false).is_err());

        let parts = plan_upload_parts(over, DEFAULT_CHUNK_BYTES, true).unwrap();
        assert_eq!(parts.len(), 2);
        assert_eq!(parts[0].len, DEFAULT_CHUNK_BYTES);
        assert_eq!(parts[0].offset, 0);
        assert_eq!(parts[1].offset, DEFAULT_CHUNK_BYTES);
        assert_eq!(parts[0].len + parts[1].len, over);
    }

    #[test]
    fn maps_global_range_across_parts() {
        let spans = map_range_to_parts(&[100, 100, 50], 90, 210).unwrap();
        assert_eq!(spans, vec![(0, 90, 99), (1, 0, 99), (2, 0, 10)]);
    }
}
