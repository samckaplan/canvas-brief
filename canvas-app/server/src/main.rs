//! Canvas App sync server: scaffold. Only `/health` and Slack signature
//! checking work; every other route answers 501 until it is built
//! (docs/ROADMAP.md, phases P3, P5, P6). Never deployed.

mod slack;

use axum::{
    body::Bytes,
    http::{HeaderMap, StatusCode},
    routing::{any, get, post},
    Json, Router,
};
use canvas_proto::ApiError;

fn app() -> Router {
    Router::new()
        .route("/health", get(|| async { "ok" }))
        .route("/slack/commands", post(slack_command))
        .route("/slack/interactivity", post(slack_command))
        .route("/slack/oauth", any(not_implemented))
        // Planned: auth, devices, account, keys, enrollments, vaults/records, stream, lists, invites, inbox.
        .nest("/v1", Router::new().fallback(not_implemented))
}

async fn not_implemented() -> (StatusCode, Json<ApiError>) {
    (
        StatusCode::NOT_IMPLEMENTED,
        Json(ApiError { error: "not_implemented".into(), message: "Sync is not built yet. See docs/ROADMAP.md.".into() }),
    )
}

async fn slack_command(headers: HeaderMap, body: Bytes) -> Result<(StatusCode, Json<ApiError>), StatusCode> {
    // An empty secret is an HMAC key anyone can reproduce, so it counts as unset.
    let secret = std::env::var("SLACK_SIGNING_SECRET").ok().filter(|s| !s.is_empty()).ok_or(StatusCode::SERVICE_UNAVAILABLE)?;
    let header = |k: &str| headers.get(k).and_then(|v| v.to_str().ok()).unwrap_or("");
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0);
    if !slack::verify(&secret, header("x-slack-request-timestamp"), &body, header("x-slack-signature"), now) {
        return Err(StatusCode::UNAUTHORIZED);
    }
    // Next (P6): seal the text to the linked user's key, store it in `inbox`, reply "Saved, encrypted."
    Ok(not_implemented().await)
}

#[tokio::main]
async fn main() {
    let addr = std::env::var("BIND").unwrap_or_else(|_| "127.0.0.1:8080".into());
    let listener = tokio::net::TcpListener::bind(&addr).await.expect("bind");
    println!("canvas_server listening on http://{addr} (scaffold, local only)");
    axum::serve(listener, app())
        .with_graceful_shutdown(async { tokio::signal::ctrl_c().await.ok(); })
        .await
        .expect("serve");
}
