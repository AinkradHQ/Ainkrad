use axum::extract::ws::WebSocketUpgrade;
use axum::response::Response;
use laravel::auth::Authenticated;
use tokio::sync::oneshot;

use crate::hub;
use crate::models::Device;

/// `GET /api/runner/link`: a machine's link to Core, as a WebSocket (contracts §Runner link).
///
/// The link task is spawned here, inside the request, so it keeps the application's context
/// (database, config); the upgraded socket is handed to it once the upgrade completes.
pub async fn show(
    Authenticated(device): Authenticated<Device>,
    upgrade: WebSocketUpgrade,
) -> Response {
    let (socket_tx, socket_rx) = oneshot::channel();
    laravel::task::spawn(async move {
        if let Ok(socket) = socket_rx.await {
            hub::serve(socket, device).await;
        }
    });
    upgrade.on_upgrade(async move |socket| {
        let _ = socket_tx.send(socket);
    })
}
