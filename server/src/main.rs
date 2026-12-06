//! Browser's server, at browser.aza.network: only what a Mac needs to sign in with aza. Browser's
//! sync data goes to the person's aza node, encrypted; nothing of it comes here.
mod signin;

use std::sync::Arc;

use axum::Json;
use axum::Router;
use axum::body::Bytes;
use axum::extract::{Path, State};
use axum::http::{StatusCode, header};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};
use serde::Deserialize;
use serde_json::json;

use signin::{Refused, SignIns};

impl IntoResponse for Refused {
    fn into_response(self) -> Response {
        match self {
            Refused::Busy => (StatusCode::SERVICE_UNAVAILABLE, Json(json!({"error": "busy"}))).into_response(),
            Refused::Bad(e) => (StatusCode::BAD_REQUEST, Json(json!({"error": e}))).into_response(),
        }
    }
}

#[derive(Deserialize)]
struct Host {
    approve: String,
}

async fn host_request(State(app): State<Arc<SignIns>>, Json(body): Json<Host>) -> Result<Json<serde_json::Value>, Refused> {
    Ok(Json(json!({"qr": app.host(&body.approve)?})))
}

async fn well_known_request(State(app): State<Arc<SignIns>>, Path(id): Path<String>) -> Response {
    match app.request(&id) {
        Some(bytes) => ([(header::CONTENT_TYPE, "application/cbor")], bytes).into_response(),
        None => StatusCode::NOT_FOUND.into_response(),
    }
}

async fn receive(State(app): State<Arc<SignIns>>, body: Bytes) -> Result<StatusCode, Refused> {
    app.receive(&body)?;
    Ok(StatusCode::NO_CONTENT)
}

/// The return URL opened in a browser: iOS opens Browser for it once it has read the app-links file.
async fn return_page() -> Html<&'static str> {
    Html(
        r#"<!doctype html><meta name="viewport" content="width=device-width"><title>Browser</title><p style="font:17px -apple-system;text-align:center;margin-top:40vh">Open this link on a device with Browser installed.</p>"#,
    )
}

async fn take_certificate(State(app): State<Arc<SignIns>>, Path(fingerprint): Path<String>) -> Response {
    match app.take(&fingerprint) {
        Some(url) => Json(json!({"url": url})).into_response(),
        None => StatusCode::NO_CONTENT.into_response(),
    }
}

fn env(key: &str, default: &str) -> String {
    std::env::var(key).unwrap_or_else(|_| default.into())
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt().with_env_filter(env("RUST_LOG", "info")).init();
    let app_id = env("BROWSER_APP", "browser.aza.network");
    let port: u16 = env("BROWSER_PORT", "8080").parse()?;
    let router = Router::new()
        .route("/healthz", get(|| async { "ok" }))
        .route("/.well-known/aza/request/{id}", get(well_known_request))
        .route("/aza", get(return_page).post(receive))
        .route("/aza/request", post(host_request))
        .route("/aza/certificate/{fingerprint}", get(take_certificate))
        .with_state(Arc::new(SignIns::new(&app_id)));
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", port)).await?;
    tracing::info!("listening on {port} for {app_id}");
    axum::serve(listener, router).await?;
    Ok(())
}
