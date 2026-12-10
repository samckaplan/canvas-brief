//! canvas_core: the Rust privacy core behind Canvas App.
//!
//! - `vault`: AES-256-GCM sealing of everything written to disk.
//! - `redact`: on-device de-identification before any cloud model call.
//! - `store`: encrypted task store and the change engine (merge, undo).

#[cfg(feature = "ffi")]
uniffi::setup_scaffolding!();

pub mod estimate;
pub mod model;
pub mod plan;
pub mod progress;
pub mod redact;
pub mod store;
pub mod vault;

pub use model::*;
pub use plan::*;
pub use progress::{Award, DailyProgress, DayActivity};
pub use redact::{Entity, EntityKind, Finding, Redactor};
pub use store::Store;

#[cfg_attr(feature = "ffi", derive(uniffi::Error))]
#[derive(Debug, thiserror::Error)]
#[cfg_attr(feature = "ffi", uniffi(flat_error))]
pub enum CoreError {
    #[error("Encryption error: {0}")]
    Crypto(String),
    #[error("Storage error: {0}")]
    Io(String),
    #[error("Could not read data: {0}")]
    Parse(String),
}

/// Fresh 32-byte key for the vault; the app stores it in the Keychain.
#[cfg_attr(feature = "ffi", uniffi::export)]
pub fn generate_key() -> Vec<u8> {
    vault::random_bytes(32)
}

/// First-guess minutes for a task title before any learning.
#[cfg_attr(feature = "ffi", uniffi::export)]
pub fn prior_minutes(title: String, priority: u8) -> u32 {
    estimate::prior_minutes(&title, priority) as u32
}

#[cfg_attr(feature = "ffi", uniffi::export)]
pub fn title_similarity(a: String, b: String) -> f64 {
    store::similarity(&a, &b)
}

/// Models sometimes wrap JSON in prose or code fences; take the outermost object.
pub(crate) fn extract_json(s: &str) -> &str {
    match (s.find('{'), s.rfind('}')) {
        (Some(a), Some(b)) if b > a => &s[a..=b],
        _ => s,
    }
}

#[cfg_attr(feature = "ffi", uniffi::export)]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}
