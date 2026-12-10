//! Wire types for the sync API (docs/ROADMAP.md). Draft: nothing calls these yet.
//! Every `ciphertext` is base64 of an envelope sealed on the client; the server
//! only stores and relays it.

use serde::{Deserialize, Serialize};

/// One encrypted record. `id` is HMAC(K_id, local_id), so it means nothing to the server.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct RecordEnvelope {
    pub id: String,
    /// Server-assigned sequence number within the vault.
    pub seq: u64,
    /// Version of the vault key that sealed it.
    pub key_version: u32,
    pub ciphertext: String,
}

/// `POST /v1/vaults/{id}/records:batch`. Rejected with 409 when the vault moved past `base_seq`.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct PushRecords {
    pub base_seq: u64,
    pub records: Vec<RecordEnvelope>,
}

/// `GET /v1/vaults/{id}/records?since=`.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct RecordsPage {
    pub records: Vec<RecordEnvelope>,
    pub latest_seq: u64,
    pub more: bool,
}

/// Account Key wrapped to one device, passkey PRF output or the recovery code.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct KeyWrap {
    pub kind: WrapKind,
    pub key_version: u32,
    pub wrapped: String,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum WrapKind {
    Device,
    PasskeyPrf,
    RecoveryCode,
}

/// A Slack capture sealed to the user's encryption key on arrival.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct InboxItem {
    pub id: String,
    pub received_at: i64,
    pub sealed: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct ApiError {
    pub error: String,
    pub message: String,
}
