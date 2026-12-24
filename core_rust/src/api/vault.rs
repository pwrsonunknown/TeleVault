use crate::runtime::get_runtime;
use crate::api::types::{RecoveryKeyBundleDto, VaultKeyDto};
use crate::crypto::argon2_aes::{
    create_wrapped_vault_key, decrypt_blob, derive_key_argon2id, recovery_key_to_kek,
};
use crate::db::repo::VaultKeyRecord;
use anyhow::{anyhow, Result};
use chrono::Utc;
use uuid::Uuid;
use zeroize::Zeroizing;

pub async fn create_vault_key(label: String, passphrase: String) -> Result<RecoveryKeyBundleDto> {
    if passphrase.len() < 8 {
        return Err(anyhow!("vault passphrase must be at least 8 characters"));
    }
    let rt = get_runtime()?;
    let wrapped = create_wrapped_vault_key(&passphrase)?;
    let vault_id = Uuid::new_v4().to_string();
    let rec = VaultKeyRecord {
        id: vault_id.clone(),
        label,
        kdf_salt: wrapped.kdf_salt.to_vec(),
        wrapped_dek_nonce: wrapped.wrapped_dek_nonce.to_vec(),
        wrapped_dek_ct: wrapped.wrapped_dek_ct,
        recovery_nonce: wrapped.recovery_nonce.to_vec(),
        recovery_ct: wrapped.recovery_ct,
        created_at: Utc::now().timestamp(),
    };
    rt.repo.save_vault_key(&rec)?;
    rt.mtproto
        .unlocked_vault_deks
        .write()
        .unwrap()
        .insert(vault_id.clone(), wrapped.dek);

    Ok(RecoveryKeyBundleDto {
        vault_id,
        recovery_key_hex: wrapped.recovery_key_hex.to_string(),
    })
}

pub async fn list_vault_keys() -> Result<Vec<VaultKeyDto>> {
    let rt = get_runtime()?;
    let keys = rt.repo.list_vault_keys()?;
    let unlocked = rt.mtproto.unlocked_vault_deks.read().unwrap();
    Ok(keys
        .into_iter()
        .map(|k| VaultKeyDto {
            is_unlocked: unlocked.contains_key(&k.id),
            id: k.id,
            label: k.label,
            created_at: k.created_at,
        })
        .collect())
}

pub async fn unlock_vault(vault_id: String, passphrase_or_recovery: String) -> Result<()> {
    let rt = get_runtime()?;
    let rec = rt
        .repo
        .get_vault_key(&vault_id)?
        .ok_or_else(|| anyhow!("vault not found"))?;

    let dek_bytes = match derive_key_argon2id(&passphrase_or_recovery, &rec.kdf_salt) {
        Ok(kek) => {
            match decrypt_blob(&kek, &rec.wrapped_dek_nonce, &rec.wrapped_dek_ct, b"TeleVault.DEK.v1") {
                Ok(b) => b,
                Err(_) => {
                    let rec_kek = recovery_key_to_kek(&passphrase_or_recovery)?;
                    decrypt_blob(&rec_kek, &rec.recovery_nonce, &rec.recovery_ct, b"TeleVault.Recovery.v1")?
                }
            }
        }
        Err(_) => {
            let rec_kek = recovery_key_to_kek(&passphrase_or_recovery)?;
            decrypt_blob(&rec_kek, &rec.recovery_nonce, &rec.recovery_ct, b"TeleVault.Recovery.v1")?
        }
    };

    if dek_bytes.len() != 32 {
        return Err(anyhow!("corrupt unwrapped DEK"));
    }
    let mut dek = Zeroizing::new([0u8; 32]);
    dek.copy_from_slice(&dek_bytes);
    rt.mtproto
        .unlocked_vault_deks
        .write()
        .unwrap()
        .insert(vault_id, dek);
    Ok(())
}

pub async fn lock_vault(vault_id: String) -> Result<()> {
    let rt = get_runtime()?;
    rt.mtproto
        .unlocked_vault_deks
        .write()
        .unwrap()
        .remove(&vault_id);
    Ok(())
}

pub async fn set_entry_vault(entry_id: String, vault_id: Option<String>) -> Result<()> {
    let rt = get_runtime()?;
    rt.repo.set_entry_vault(&entry_id, vault_id.as_deref())
}
