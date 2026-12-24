use aes_gcm::{
    aead::{Aead, KeyInit, Payload},
    Aes256Gcm, Nonce,
};
use anyhow::{anyhow, Context, Result};
use argon2::{Algorithm, Argon2, Params, Version};
use rand::RngCore;
use sha2::{Digest, Sha256};
use std::io::{Read, Write};
use zeroize::{Zeroize, Zeroizing};

/// Magic header for TeleVault client-side encrypted Vault files (`TVENC1\0`).
pub const VAULT_MAGIC: &[u8; 7] = b"TVENC1\0";
/// Streaming chunk size for Vault file encryption (1 MiB plaintext per chunk).
pub const VAULT_CHUNK_SIZE: usize = 1024 * 1024;
/// AES-GCM tag length in bytes.
pub const AES_TAG_LEN: usize = 16;

/// Derives a 32-byte key from a passphrase and 16-byte salt using Argon2id.
pub fn derive_key_argon2id(passphrase: &str, salt: &[u8]) -> Result<Zeroizing<[u8; 32]>> {
    let params = Params::new(64 * 1024, 3, 1, Some(32))
        .map_err(|e| anyhow!("invalid Argon2id params: {e}"))?;
    let argon2 = Argon2::new(Algorithm::Argon2id, Version::V0x13, params);
    let mut out = Zeroizing::new([0u8; 32]);
    argon2
        .hash_password_into(passphrase.as_bytes(), salt, out.as_mut())
        .map_err(|e| anyhow!("Argon2id derivation failed: {e}"))?;
    Ok(out)
}

pub fn random_bytes<const N: usize>() -> [u8; N] {
    let mut buf = [0u8; N];
    rand::thread_rng().fill_bytes(&mut buf);
    buf
}

/// Encrypts a short blob with AES-256-GCM and a fresh 96-bit nonce.
pub fn encrypt_blob(
    key: &[u8; 32],
    plaintext: &[u8],
    aad: &[u8],
) -> Result<([u8; 12], Vec<u8>)> {
    let cipher = Aes256Gcm::new_from_slice(key).context("invalid AES-256 key")?;
    let nonce_bytes: [u8; 12] = random_bytes();
    let nonce = Nonce::from_slice(&nonce_bytes);
    let ct = cipher
        .encrypt(
            nonce,
            Payload {
                msg: plaintext,
                aad,
            },
        )
        .map_err(|_| anyhow!("AES-256-GCM encryption failed"))?;
    Ok((nonce_bytes, ct))
}

/// Decrypts a short blob with AES-256-GCM.
pub fn decrypt_blob(
    key: &[u8; 32],
    nonce_bytes: &[u8],
    ciphertext: &[u8],
    aad: &[u8],
) -> Result<Vec<u8>> {
    if nonce_bytes.len() != 12 {
        return Err(anyhow!("invalid AES-GCM nonce length"));
    }
    let cipher = Aes256Gcm::new_from_slice(key).context("invalid AES-256 key")?;
    let nonce = Nonce::from_slice(nonce_bytes);
    cipher
        .decrypt(
            nonce,
            Payload {
                msg: ciphertext,
                aad,
            },
        )
        .map_err(|_| anyhow!("AES-256-GCM decryption failed (wrong key or tampered data)"))
}

/// Wraps a random 32-byte Vault DEK with both a user passphrase (Argon2id)
/// and a generated 32-byte recovery key (returned once as hex for export).
pub struct WrappedVaultKey {
    pub kdf_salt: [u8; 16],
    pub wrapped_dek_nonce: [u8; 12],
    pub wrapped_dek_ct: Vec<u8>,
    pub recovery_nonce: [u8; 12],
    pub recovery_ct: Vec<u8>,
    pub recovery_key_hex: Zeroizing<String>,
    pub dek: Zeroizing<[u8; 32]>,
}

pub fn create_wrapped_vault_key(passphrase: &str) -> Result<WrappedVaultKey> {
    let dek = Zeroizing::new(random_bytes::<32>());
    let kdf_salt: [u8; 16] = random_bytes();
    let kek = derive_key_argon2id(passphrase, &kdf_salt)?;
    let (wrapped_dek_nonce, wrapped_dek_ct) = encrypt_blob(&kek, dek.as_ref(), b"TeleVault.DEK.v1")?;

    let recovery_raw = Zeroizing::new(random_bytes::<32>());
    let recovery_key_hex = Zeroizing::new(hex::encode(recovery_raw.as_ref()));
    let recovery_kek = recovery_key_to_kek(&recovery_key_hex)?;
    let (recovery_nonce, recovery_ct) =
        encrypt_blob(&recovery_kek, dek.as_ref(), b"TeleVault.Recovery.v1")?;

    Ok(WrappedVaultKey {
        kdf_salt,
        wrapped_dek_nonce,
        wrapped_dek_ct,
        recovery_nonce,
        recovery_ct,
        recovery_key_hex,
        dek,
    })
}

pub fn recovery_key_to_kek(recovery_hex: &str) -> Result<Zeroizing<[u8; 32]>> {
    let cleaned = recovery_hex.trim().replace(['-', ' '], "");
    let raw = hex::decode(cleaned).context("recovery key must be valid hex")?;
    if raw.len() != 32 {
        return Err(anyhow!("recovery key must be 32 bytes (64 hex characters)"));
    }
    let mut hasher = Sha256::new();
    hasher.update(b"TeleVault.RecoveryKDF.v1");
    hasher.update(&raw);
    let mut out = Zeroizing::new([0u8; 32]);
    out.copy_from_slice(&hasher.finalize());
    Ok(out)
}

/// Streaming chunked AES-256-GCM file encryption.
/// Format:
///   [7B magic "TVENC1\0"]
///   [12B base_nonce_prefix]
///   [8B original_plaintext_size LE u64]
///   repeated chunks of up to `VAULT_CHUNK_SIZE`:
///     [4B plaintext_len LE u32][ciphertext + 16B GCM tag]
/// Nonce per chunk = base_nonce[0..8] || (chunk_index as u32 LE XOR base_nonce[8..12]),
/// bound via AAD = chunk_index || plaintext_len.
pub fn encrypt_reader_to_writer<R: Read, W: Write>(
    dek: &[u8; 32],
    plaintext_size: u64,
    mut reader: R,
    mut writer: W,
) -> Result<u64> {
    let cipher = Aes256Gcm::new_from_slice(dek).context("invalid AES-256 key")?;
    let base_nonce: [u8; 12] = random_bytes();

    writer.write_all(VAULT_MAGIC)?;
    writer.write_all(&base_nonce)?;
    writer.write_all(&plaintext_size.to_le_bytes())?;
    let mut total_written: u64 = (VAULT_MAGIC.len() + 12 + 8) as u64;

    let mut buf = vec![0u8; VAULT_CHUNK_SIZE];
    let mut chunk_idx: u32 = 0;

    loop {
        let n = read_full_or_eof(&mut reader, &mut buf)?;
        if n == 0 {
            break;
        }
        let chunk_nonce = derive_chunk_nonce(&base_nonce, chunk_idx);
        let mut aad = [0u8; 8];
        aad[0..4].copy_from_slice(&chunk_idx.to_le_bytes());
        aad[4..8].copy_from_slice(&(n as u32).to_le_bytes());

        let ct = cipher
            .encrypt(
                Nonce::from_slice(&chunk_nonce),
                Payload {
                    msg: &buf[..n],
                    aad: &aad,
                },
            )
            .map_err(|_| anyhow!("AES-256-GCM chunk encryption failed"))?;

        writer.write_all(&(n as u32).to_le_bytes())?;
        writer.write_all(&ct)?;
        total_written += 4 + ct.len() as u64;
        chunk_idx = chunk_idx
            .checked_add(1)
            .ok_or_else(|| anyhow!("chunk counter overflow"))?;
    }

    buf.zeroize();
    writer.flush()?;
    Ok(total_written)
}

/// Streaming chunked AES-256-GCM decryption, verifying exact expected plaintext size.
pub fn decrypt_reader_to_writer<R: Read, W: Write>(
    dek: &[u8; 32],
    mut reader: R,
    mut writer: W,
) -> Result<u64> {
    let cipher = Aes256Gcm::new_from_slice(dek).context("invalid AES-256 key")?;

    let mut header = [0u8; 7 + 12 + 8];
    reader
        .read_exact(&mut header)
        .context("truncated vault header")?;
    if &header[0..7] != VAULT_MAGIC {
        return Err(anyhow!("invalid vault file header"));
    }
    let mut base_nonce = [0u8; 12];
    base_nonce.copy_from_slice(&header[7..19]);
    let expected_size = u64::from_le_bytes(header[19..27].try_into().unwrap());

    let mut total_plain: u64 = 0;
    let mut chunk_idx: u32 = 0;
    let mut len_buf = [0u8; 4];

    while read_exact_or_eof(&mut reader, &mut len_buf)? {
        let plain_len = u32::from_le_bytes(len_buf) as usize;
        if plain_len == 0 || plain_len > VAULT_CHUNK_SIZE {
            return Err(anyhow!("corrupt vault chunk length: {plain_len}"));
        }
        let mut ct = vec![0u8; plain_len + AES_TAG_LEN];
        reader
            .read_exact(&mut ct)
            .context("truncated vault ciphertext chunk")?;

        let chunk_nonce = derive_chunk_nonce(&base_nonce, chunk_idx);
        let mut aad = [0u8; 8];
        aad[0..4].copy_from_slice(&chunk_idx.to_le_bytes());
        aad[4..8].copy_from_slice(&(plain_len as u32).to_le_bytes());

        let mut pt = cipher
            .decrypt(
                Nonce::from_slice(&chunk_nonce),
                Payload { msg: &ct, aad: &aad },
            )
            .map_err(|_| anyhow!("vault chunk {chunk_idx} authentication failed"))?;

        writer.write_all(&pt)?;
        pt.zeroize();
        total_plain += plain_len as u64;
        chunk_idx = chunk_idx
            .checked_add(1)
            .ok_or_else(|| anyhow!("chunk counter overflow"))?;
    }

    if total_plain != expected_size {
        return Err(anyhow!(
            "vault decrypted byte count mismatch: got {total_plain}, expected {expected_size}"
        ));
    }
    writer.flush()?;
    Ok(total_plain)
}

/// Computes encrypted byte size for a given plaintext byte size under TVENC1 format.
pub fn encrypted_size_for_plaintext(plaintext_size: u64) -> u64 {
    let header_len = (VAULT_MAGIC.len() + 12 + 8) as u64;
    if plaintext_size == 0 {
        return header_len;
    }
    let chunk = VAULT_CHUNK_SIZE as u64;
    let num_chunks = plaintext_size.div_ceil(chunk);
    header_len + plaintext_size + num_chunks * (4 + AES_TAG_LEN as u64)
}

fn derive_chunk_nonce(base_nonce: &[u8; 12], chunk_idx: u32) -> [u8; 12] {
    let mut nonce = *base_nonce;
    let tail = u32::from_le_bytes(base_nonce[8..12].try_into().unwrap()) ^ chunk_idx;
    nonce[8..12].copy_from_slice(&tail.to_le_bytes());
    nonce
}

fn read_full_or_eof<R: Read>(reader: &mut R, buf: &mut [u8]) -> Result<usize> {
    let mut filled = 0;
    while filled < buf.len() {
        match reader.read(&mut buf[filled..])? {
            0 => break,
            n => filled += n,
        }
    }
    Ok(filled)
}

fn read_exact_or_eof<R: Read>(reader: &mut R, buf: &mut [u8]) -> Result<bool> {
    let mut filled = 0;
    while filled < buf.len() {
        match reader.read(&mut buf[filled..])? {
            0 if filled == 0 => return Ok(false),
            0 => return Err(anyhow!("unexpected EOF in vault chunk frame")),
            n => filled += n,
        }
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn vault_key_wrap_and_recovery() {
        let wrapped = create_wrapped_vault_key("correct horse battery staple").expect("wrap");
        let kek = derive_key_argon2id("correct horse battery staple", &wrapped.kdf_salt)
            .expect("argon2");
        let dek1 = decrypt_blob(&kek, &wrapped.wrapped_dek_nonce, &wrapped.wrapped_dek_ct, b"TeleVault.DEK.v1")
            .expect("unwrap with passphrase");
        assert_eq!(dek1.as_slice(), wrapped.dek.as_ref());

        let rec_kek = recovery_key_to_kek(&wrapped.recovery_key_hex).expect("recovery kdf");
        let dek2 = decrypt_blob(
            &rec_kek,
            &wrapped.recovery_nonce,
            &wrapped.recovery_ct,
            b"TeleVault.Recovery.v1",
        )
        .expect("unwrap with recovery key");
        assert_eq!(dek2.as_slice(), wrapped.dek.as_ref());
    }

    #[test]
    fn vault_streaming_encrypt_decrypt_roundtrip() {
        let dek = random_bytes::<32>();
        let payload = vec![0xA5u8; VAULT_CHUNK_SIZE + 13_337];
        let mut encrypted = Vec::new();
        let written = encrypt_reader_to_writer(
            &dek,
            payload.len() as u64,
            Cursor::new(&payload),
            &mut encrypted,
        )
        .expect("encrypt");
        assert_eq!(written, encrypted.len() as u64);
        assert_eq!(written, encrypted_size_for_plaintext(payload.len() as u64));

        let mut decrypted = Vec::new();
        let plain_len = decrypt_reader_to_writer(&dek, Cursor::new(&encrypted), &mut decrypted)
            .expect("decrypt");
        assert_eq!(plain_len, payload.len() as u64);
        assert_eq!(decrypted, payload);

        // Tampering a ciphertext byte must fail authentication
        let mut tampered = encrypted.clone();
        let last = tampered.len() - 5;
        tampered[last] ^= 0x01;
        let mut bad_out = Vec::new();
        assert!(decrypt_reader_to_writer(&dek, Cursor::new(&tampered), &mut bad_out).is_err());
    }
}
