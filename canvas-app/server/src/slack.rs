//! Slack request signing: https://api.slack.com/authentication/verifying-requests-from-slack

use hmac::{Hmac, Mac};
use sha2::Sha256;
use subtle::ConstantTimeEq;

/// Requests older (or newer) than this are replays.
const MAX_SKEW_SECS: i64 = 5 * 60;

pub fn verify(secret: &str, timestamp: &str, body: &[u8], signature: &str, now: i64) -> bool {
    if secret.is_empty() {
        return false;
    }
    let Ok(ts) = timestamp.parse::<i64>() else { return false };
    if (now - ts).abs() > MAX_SKEW_SECS {
        return false;
    }
    let Some(sig) = signature.strip_prefix("v0=").and_then(|h| hex::decode(h).ok()) else { return false };
    let mut mac = Hmac::<Sha256>::new_from_slice(secret.as_bytes()).expect("any key length");
    mac.update(format!("v0:{ts}:").as_bytes());
    mac.update(body);
    mac.finalize().into_bytes().as_slice().ct_eq(&sig).into()
}

#[cfg(test)]
mod tests {
    use super::*;

    // Example from Slack's documentation.
    const SECRET: &str = "8f742231b10e8888abcd99yyyzzz85a5";
    const TS: &str = "1531420618";
    const BODY: &str = "token=xyzz0WbapA4vBCDEFasx0q6G&team_id=T1DC2JH3J&team_domain=testteamnow&channel_id=G8PSS9T3V&channel_name=foobar&user_id=U2CERLKJA&user_name=roadrunner&command=%2Fwebhook-collect&text=&response_url=https%3A%2F%2Fhooks.slack.com%2Fcommands%2FT1DC2JH3J%2F397700885554%2F96rGlfmibIGlgcZRskXaIFfN&trigger_id=398738663015.47445629121.803a0bc887a14d10d2c447fce8b6703c";
    const SIG: &str = "v0=a2114d57b48eac39b9ad189dd8316235a7b4a8d21a10bd27519666489c69b503";

    #[test]
    fn accepts_slack_example() {
        assert!(verify(SECRET, TS, BODY.as_bytes(), SIG, 1531420618 + 10));
    }

    #[test]
    fn rejects_empty_secret_even_with_a_matching_signature() {
        let mut mac = Hmac::<Sha256>::new_from_slice(b"").unwrap();
        mac.update(format!("v0:{TS}:").as_bytes());
        mac.update(BODY.as_bytes());
        let sig = format!("v0={}", hex::encode(mac.finalize().into_bytes().as_slice()));
        assert!(!verify("", TS, BODY.as_bytes(), &sig, 1531420618));
    }

    #[test]
    fn rejects_tampering_replay_and_garbage() {
        assert!(!verify(SECRET, TS, b"token=evil", SIG, 1531420618));
        assert!(!verify(SECRET, TS, BODY.as_bytes(), SIG, 1531420618 + 301));
        assert!(!verify("wrong", TS, BODY.as_bytes(), SIG, 1531420618));
        assert!(!verify(SECRET, "nope", BODY.as_bytes(), SIG, 1531420618));
        assert!(!verify(SECRET, TS, BODY.as_bytes(), "a2114d57", 1531420618));
    }
}
