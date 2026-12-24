use rand::RngCore;
use sha2::{Digest, Sha256};

/// Generates a 32-byte URL-safe capability token (43 base64url chars) and its SHA-256 hex digest.
pub fn generate_capability_token() -> (String, String) {
    let mut raw = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut raw);
    use base64::Engine;
    let token = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(raw);
    let hash_hex = hash_token_sha256(&token);
    (token, hash_hex)
}

/// Computes lowercase SHA-256 hex digest of a capability token.
pub fn hash_token_sha256(token: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(token.as_bytes());
    hex::encode(hasher.finalize())
}

/// Constant-time verification of a candidate capability token against a stored SHA-256 hex digest.
pub fn verify_capability_token(candidate: &str, expected_sha256_hex: &str) -> bool {
    let candidate_hash = hash_token_sha256(candidate);
    constant_time_eq(candidate_hash.as_bytes(), expected_sha256_hex.as_bytes())
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn capability_token_verification() {
        let (token, digest) = generate_capability_token();
        assert!(verify_capability_token(&token, &digest));
        assert!(!verify_capability_token("wrong-token", &digest));
    }
}
