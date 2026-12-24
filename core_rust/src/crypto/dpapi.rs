use anyhow::{Context, Result};

/// Protects arbitrary secret bytes using Windows DPAPI (`CryptProtectData`)
/// scoped to the current Windows user account (`CRYPTPROTECT_UI_FORBIDDEN`).
#[cfg(windows)]
pub fn protect_for_current_user(plaintext: &[u8], entropy: &[u8]) -> Result<Vec<u8>> {
    use std::ptr::null_mut;
    use windows::core::PCWSTR;
    use windows::Win32::Foundation::{LocalFree, HLOCAL};
    use windows::Win32::Security::Cryptography::{
        CryptProtectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
    };

    let data_in = CRYPT_INTEGER_BLOB {
        cbData: plaintext.len() as u32,
        pbData: plaintext.as_ptr() as *mut u8,
    };
    let entropy_blob = CRYPT_INTEGER_BLOB {
        cbData: entropy.len() as u32,
        pbData: entropy.as_ptr() as *mut u8,
    };
    let mut data_out = CRYPT_INTEGER_BLOB::default();

    unsafe {
        CryptProtectData(
            &data_in,
            PCWSTR::null(),
            if entropy.is_empty() {
                None
            } else {
                Some(&entropy_blob)
            },
            None,
            None,
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut data_out,
        )
        .context("CryptProtectData failed")?;

        let slice = std::slice::from_raw_parts(data_out.pbData, data_out.cbData as usize);
        let result = slice.to_vec();
        let _ = LocalFree(HLOCAL(data_out.pbData as *mut _));
        let _ = null_mut::<u8>();
        Ok(result)
    }
}

/// Unprotects DPAPI-encrypted bytes for the current Windows user account.
#[cfg(windows)]
pub fn unprotect_for_current_user(ciphertext: &[u8], entropy: &[u8]) -> Result<Vec<u8>> {
    use windows::Win32::Foundation::{LocalFree, HLOCAL};
    use windows::Win32::Security::Cryptography::{
        CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
    };

    let data_in = CRYPT_INTEGER_BLOB {
        cbData: ciphertext.len() as u32,
        pbData: ciphertext.as_ptr() as *mut u8,
    };
    let entropy_blob = CRYPT_INTEGER_BLOB {
        cbData: entropy.len() as u32,
        pbData: entropy.as_ptr() as *mut u8,
    };
    let mut data_out = CRYPT_INTEGER_BLOB::default();

    unsafe {
        CryptUnprotectData(
            &data_in,
            None,
            if entropy.is_empty() {
                None
            } else {
                Some(&entropy_blob)
            },
            None,
            None,
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut data_out,
        )
        .context("CryptUnprotectData failed")?;

        let slice = std::slice::from_raw_parts(data_out.pbData, data_out.cbData as usize);
        let result = slice.to_vec();
        let _ = LocalFree(HLOCAL(data_out.pbData as *mut _));
        Ok(result)
    }
}

#[cfg(not(windows))]
pub fn protect_for_current_user(plaintext: &[u8], _entropy: &[u8]) -> Result<Vec<u8>> {
    Ok(plaintext.to_vec())
}

#[cfg(not(windows))]
pub fn unprotect_for_current_user(ciphertext: &[u8], _entropy: &[u8]) -> Result<Vec<u8>> {
    Ok(ciphertext.to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dpapi_roundtrip_with_entropy() {
        let secret = b"televault-master-dek-material-32b";
        let entropy = b"TeleVault.LocalStore.v1";
        let protected = protect_for_current_user(secret, entropy).expect("DPAPI protect");
        assert_ne!(protected.as_slice(), secret);
        let recovered = unprotect_for_current_user(&protected, entropy).expect("DPAPI unprotect");
        assert_eq!(recovered.as_slice(), secret);
    }

    #[test]
    fn dpapi_rejects_wrong_entropy() {
        let secret = b"televault-secret";
        let protected = protect_for_current_user(secret, b"entropy-a").expect("protect");
        assert!(unprotect_for_current_user(&protected, b"entropy-b").is_err());
    }
}
