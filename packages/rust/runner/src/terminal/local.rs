//! Viewers on this computer. The Mac app beside its machine reads a terminal's output and types
//! into it here, instead of through Core and back: twice across the internet for each key.
//! Core still opens, sizes, lists and ends terminals, and still gets all output, for every other
//! device; the app draws whichever copy of a byte comes first (by offset).
//!
//! It listens on `127.0.0.1`, on a free port, with a fresh token; both are in [`FILE`] (0600) in
//! the state folder, with this machine's id, so the app knows which terminals are its own.
//! `ws://127.0.0.1:<port>/terminals/<id>?after=<offset>`, `Authorization: Bearer <token>`:
//! - binary, machine → app: output frames as Core's attach sends them (offset, then bytes):
//!   first what it holds from `after` (maybe nothing), then each chunk as the terminal writes it;
//! - binary, app → machine: typed bytes, at most [`MAX_INPUT_FRAME`] a frame.

use std::sync::Arc;
use std::sync::mpsc as sync_mpsc;

use ainkrad_protocol::api::{MAX_INPUT_FRAME, output_frame};
use futures_util::{SinkExt, StreamExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::broadcast::error::RecvError;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::handshake::server::{ErrorResponse, Request, Response};
use tokio_tungstenite::tungstenite::http::StatusCode;

use super::Terminals;
use super::pump::Shared;
use crate::state::State;

/// Where the app finds the port and token, in the state folder.
pub const FILE: &str = "local.json";

/// Serves viewers until the machine stops. Writes [`FILE`] once it listens.
pub async fn serve(terminals: Terminals, state: State, device_id: String) -> crate::Result<()> {
    let io = |source| crate::Error::Io {
        path: state.dir().join(FILE),
        source,
    };
    let listener = TcpListener::bind(("127.0.0.1", 0)).await.map_err(io)?;
    let port = listener.local_addr().map_err(io)?.port();
    let token = token().map_err(io)?;
    let file = serde_json::json!({ "device_id": device_id, "port": port, "token": token });
    state.write_private(FILE, file.to_string().as_bytes())?;
    let bearer: Arc<str> = format!("Bearer {token}").into();
    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                tokio::spawn(view(stream, terminals.clone(), Arc::clone(&bearer)));
            }
            // Out of file descriptors, say: wait a moment rather than spin.
            Err(error) => {
                tracing::warn!(%error, "couldn't take a local terminal viewer");
                tokio::time::sleep(std::time::Duration::from_millis(100)).await;
            }
        }
    }
}

/// One viewer: its terminal's output from where it asked, and what it types.
async fn view(stream: TcpStream, terminals: Terminals, bearer: Arc<str>) {
    let mut asked = None;
    let check = |request: &Request, response: Response| -> Result<Response, ErrorResponse> {
        let (shared, input, after) = attach(&terminals, request, &bearer)?;
        asked = Some((shared, input, after));
        Ok(response)
    };
    let Ok(mut socket) = tokio_tungstenite::accept_hdr_async(stream, check).await else {
        return;
    };
    let Some((shared, input, after)) = asked else {
        return;
    };
    let ((offset, data), mut chunks) = shared.watch(after);
    // Not held: when the terminal ends, its feed closes and so does this socket.
    drop(shared);
    // Sent even when empty: the first frame tells the viewer it is attached.
    if socket.send(frame(offset, &data)).await.is_err() {
        return;
    }
    loop {
        tokio::select! {
            chunk = chunks.recv() => match chunk {
                Ok((offset, data)) => {
                    if socket.send(frame(offset, &data)).await.is_err() {
                        return;
                    }
                }
                // Fell behind, or the terminal ended: it reconnects, from what it drew.
                Err(RecvError::Lagged(_) | RecvError::Closed) => break,
            },
            message = socket.next() => match message {
                Some(Ok(Message::Binary(data))) if data.len() <= MAX_INPUT_FRAME => {
                    // Waits for room: a shell that stops reading holds up this viewer's typing.
                    let input = input.clone();
                    let sent = tokio::task::spawn_blocking(move || input.send(data.to_vec())).await;
                    if !matches!(sent, Ok(Ok(()))) {
                        break;
                    }
                }
                Some(Ok(Message::Binary(_) | Message::Close(_)) | Err(_)) | None => break,
                Some(Ok(_)) => {}
            },
        }
    }
    let _ = socket.close(None).await;
}

type Attached = (Arc<Shared>, sync_mpsc::SyncSender<Vec<u8>>, u64);

/// The terminal a request names, if it carries the token and that terminal is open here.
#[allow(clippy::result_large_err, reason = "tungstenite's own error response")]
fn attach(
    terminals: &Terminals,
    request: &Request,
    bearer: &str,
) -> Result<Attached, ErrorResponse> {
    let refuse = |status: StatusCode| {
        let mut response = ErrorResponse::new(None);
        *response.status_mut() = status;
        response
    };
    let given = request
        .headers()
        .get("authorization")
        .map(|value| value.as_bytes())
        .unwrap_or_default();
    if aws_lc_rs::constant_time::verify_slices_are_equal(given, bearer.as_bytes()).is_err() {
        return Err(refuse(StatusCode::UNAUTHORIZED));
    }
    let id = (request.uri().path())
        .strip_prefix("/terminals/")
        .ok_or_else(|| refuse(StatusCode::NOT_FOUND))?;
    let after = (request.uri().query().unwrap_or_default().split('&'))
        .find_map(|pair| pair.strip_prefix("after="))
        .and_then(|after| after.parse().ok())
        .unwrap_or(0);
    let (shared, input) = terminals
        .local(id)
        .ok_or_else(|| refuse(StatusCode::NOT_FOUND))?;
    Ok((shared, input, after))
}

fn frame(offset: u64, data: &[u8]) -> Message {
    Message::Binary(output_frame(offset, data).into())
}

/// 32 random bytes, as hex.
fn token() -> std::io::Result<String> {
    let mut bytes = [0u8; 32];
    aws_lc_rs::rand::fill(&mut bytes).map_err(|_| std::io::Error::other("no randomness"))?;
    Ok(crate::text::hex(&bytes))
}
