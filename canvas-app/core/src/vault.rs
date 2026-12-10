//! AES-256-GCM sealing for everything Canvas App writes to disk.
//!
//! File layout: `CVA1` magic (4) | nonce (12) | ciphertext + tag.
//! The 32-byte key lives in the iOS Keychain (this-device-only) and is
//! handed to Rust only to open the store.

use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Nonce};

use crate::CoreError;

const MAGIC: &[u8; 4] = b"CVA1";
const AAD: &[u8] = b"canvas-app/store/v1";
const NONCE_LEN: usize = 12;

pub fn random_bytes(n: usize) -> Vec<u8> {
    let mut buf = vec![0u8; n];
    getrandom::getrandom(&mut buf).expect("OS random source unavailable");
    buf
}

fn cipher(key: &[u8]) -> Result<Aes256Gcm, CoreError> {
    if key.len() != 32 {
        return Err(CoreError::Crypto(format!("key must be 32 bytes, got {}", key.len())));
    }
    Aes256Gcm::new_from_slice(key).map_err(|e| CoreError::Crypto(e.to_string()))
}

pub fn seal(key: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, CoreError> {
    let nonce = random_bytes(NONCE_LEN);
    let ct = cipher(key)?
        .encrypt(Nonce::from_slice(&nonce), Payload { msg: plaintext, aad: AAD })
        .map_err(|_| CoreError::Crypto("encryption failed".into()))?;
    let mut out = Vec::with_capacity(4 + NONCE_LEN + ct.len());
    out.extend_from_slice(MAGIC);
    out.extend_from_slice(&nonce);
    out.extend_from_slice(&ct);
    Ok(out)
}

pub fn open(key: &[u8], sealed: &[u8]) -> Result<Vec<u8>, CoreError> {
    if sealed.len() < 4 + NONCE_LEN + 16 || &sealed[..4] != MAGIC {
        return Err(CoreError::Crypto("not a Canvas App vault file".into()));
    }
    let (nonce, ct) = sealed[4..].split_at(NONCE_LEN);
    cipher(key)?
        .decrypt(Nonce::from_slice(nonce), Payload { msg: ct, aad: AAD })
        .map_err(|_| CoreError::Crypto("wrong key or file was tampered with".into()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip_and_tamper() {
        let key = random_bytes(32);
        let sealed = seal(&key, b"call mom about insurance").unwrap();
        assert_eq!(open(&key, &sealed).unwrap(), b"call mom about insurance");
        assert!(!sealed.windows(4).any(|w| w == b"call"), "plaintext leaked");

        let mut bad = sealed.clone();
        *bad.last_mut().unwrap() ^= 1;
        assert!(open(&key, &bad).is_err());
        assert!(open(&random_bytes(32), &sealed).is_err());
        assert!(seal(&[0u8; 16], b"x").is_err());
    }
}
