//! The machine's one link to Core: a WebSocket to `GET /api/runner/link`, opened by the machine,
//! so Core never needs to reach it. Frames are the protocol's [`Up`] and [`Down`].
//!
//! [`run`] keeps the link up for as long as the machine runs: it says `hello` first on every
//! connection, answers `ping`, hands every other frame to the sessions, and sends what they
//! queue. When the link drops it reconnects with jittered backoff, 0.5 s up to 30 s; sessions
//! keep running meanwhile. A 401 means this machine was removed from Core, and it stops.

use std::sync::Arc;
use std::time::Duration;

use ainkrad_protocol::link::{Down, Up};
use futures_util::{SinkExt, StreamExt};
use rustls_platform_verifier::BuilderVerifierExt;
use tokio::sync::mpsc;
use tokio::time::{Instant, interval, sleep, timeout};
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::http::{HeaderValue, StatusCode};
use tokio_tungstenite::tungstenite::{self, Message};
use tokio_tungstenite::{Connector, connect_async_tls_with_config};

use crate::state::Credentials;
use crate::{Error, Result};

/// How often the machine pings Core, so a dead connection is noticed.
const PING_EVERY: Duration = Duration::from_secs(30);
/// No frame for this long means the connection is dead, even if TCP says otherwise.
const SILENT_FOR: Duration = Duration::from_secs(75);
/// How long connecting may take.
const CONNECT_WITHIN: Duration = Duration::from_secs(20);
/// A connection that lasted this long was healthy, so the next reconnect starts fast again.
const STABLE_FOR: Duration = Duration::from_secs(30);

/// The wait between reconnects: doubles from `min` to `max`, each wait randomly between half
/// and all of it, so many machines don't reconnect in step after Core restarts.
#[derive(Debug, Clone, Copy)]
pub struct Backoff {
    /// The first wait.
    pub min: Duration,
    /// The longest wait.
    pub max: Duration,
}

impl Default for Backoff {
    fn default() -> Self {
        Self {
            min: Duration::from_millis(500),
            max: Duration::from_secs(30),
        }
    }
}

impl Backoff {
    fn wait(&self, failures: u32) -> Duration {
        let full = self.min.saturating_mul(1 << failures.min(16)).min(self.max);
        full / 2 + full.mul_f64(random_fraction() / 2.0)
    }
}

/// A number in [0, 1) from the standard library's per-process random hasher keys.
fn random_fraction() -> f64 {
    use std::hash::{BuildHasher, RandomState};
    let bits = RandomState::new().hash_one(Instant::now()) >> 11;
    bits as f64 / (1u64 << 53) as f64
}

/// Why the link stopped for good.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stopped {
    /// The sessions closed their side of the channels.
    Shutdown,
    /// Core no longer knows this machine's token: it was removed.
    Revoked,
    /// A new version is in place (`self_update`): the service starts it.
    Updated,
}

/// Keeps the link to Core up until the machine is removed or the sessions close their side of
/// the channels.
///
/// `hello` builds the first frame of each connection, so it reports the machine as it is at
/// that moment. Frames from Core go to `down`; frames in `up` go to Core.
pub async fn run(
    credentials: &Credentials,
    hello: impl Fn() -> Up,
    down: mpsc::Sender<Down>,
    mut up: mpsc::Receiver<Up>,
    backoff: Backoff,
) -> Result<Stopped> {
    let url = link_url(&credentials.core_url)?;
    let mut failures = 0;
    loop {
        match connect(&url, &credentials.token).await {
            Ok(socket) => {
                tracing::info!(core = %credentials.core_url, "linked to Core");
                let linked_at = Instant::now();
                match serve(socket, hello(), &down, &mut up).await {
                    Ended::Shutdown => return Ok(Stopped::Shutdown),
                    Ended::Dropped(why) => tracing::warn!(%why, "link to Core dropped"),
                }
                // A Core that accepts and drops at once must not be redialled at full speed.
                if linked_at.elapsed() >= STABLE_FOR {
                    failures = 0;
                }
            }
            Err(Failure::Revoked) => return Ok(Stopped::Revoked),
            Err(Failure::Other(why)) => tracing::warn!(%why, "can't reach Core"),
        }
        let wait = backoff.wait(failures);
        failures = failures.saturating_add(1);
        tracing::info!(?wait, "reconnecting to Core");
        tokio::select! {
            () = sleep(wait) => {}
            () = down.closed() => return Ok(Stopped::Shutdown),
        }
    }
}

type Socket =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

enum Failure {
    Revoked,
    Other(String),
}

enum Ended {
    Shutdown,
    Dropped(String),
}

/// `https://core` → `wss://core/api/runner/link`.
fn link_url(core_url: &str) -> Result<String> {
    if let Some(rest) = core_url.strip_prefix("https://") {
        Ok(format!("wss://{rest}/api/runner/link"))
    } else if let Some(rest) = core_url.strip_prefix("http://") {
        Ok(format!("ws://{rest}/api/runner/link"))
    } else {
        Err(Error::BadUrl(core_url.to_owned()))
    }
}

async fn connect(url: &str, token: &str) -> Result<Socket, Failure> {
    let other = |e: &dyn std::fmt::Display| Failure::Other(e.to_string());
    let mut request = url.into_client_request().map_err(|e| other(&e))?;
    let bearer = HeaderValue::from_str(&format!("Bearer {token}")).map_err(|e| other(&e))?;
    request.headers_mut().insert("authorization", bearer);
    let connector = Connector::Rustls(tls().map_err(|e| other(&e))?);

    let connecting = connect_async_tls_with_config(request, None, false, Some(connector));
    match timeout(CONNECT_WITHIN, connecting).await {
        Err(_) => Err(Failure::Other("connecting took too long".into())),
        Ok(Ok((socket, _))) => Ok(socket),
        Ok(Err(tungstenite::Error::Http(response)))
            if response.status() == StatusCode::UNAUTHORIZED =>
        {
            Err(Failure::Revoked)
        }
        Ok(Err(e)) => Err(other(&e)),
    }
}

/// The system's trusted roots, as for the REST calls; also for the CLI's terminal sockets.
pub fn tls() -> Result<Arc<rustls::ClientConfig>, rustls::Error> {
    let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let config = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()?
        .with_platform_verifier()?
        .with_no_client_auth();
    Ok(Arc::new(config))
}

/// One connection, from `hello` until it drops.
async fn serve(
    mut socket: Socket,
    hello: Up,
    down: &mpsc::Sender<Down>,
    up: &mut mpsc::Receiver<Up>,
) -> Ended {
    if let Err(e) = send(&mut socket, &hello).await {
        return Ended::Dropped(e.to_string());
    }
    let mut ping = interval(PING_EVERY);
    let mut heard = Instant::now();
    loop {
        tokio::select! {
            frame = socket.next() => {
                heard = Instant::now();
                match frame {
                    Some(Ok(Message::Text(text))) => match serde_json::from_str::<Down>(&text) {
                        Ok(Down::Ping) => {
                            // Off the runtime's thread: on macOS it runs two commands.
                            let memory = tokio::task::spawn_blocking(crate::join::memory_now)
                                .await
                                .ok()
                                .flatten();
                            let pong = Up::Pong {
                                free_memory_mb: memory.map(|now| now.free_mb),
                                low_memory: memory.map(|now| now.low),
                            };
                            if let Err(e) = send(&mut socket, &pong).await {
                                return Ended::Dropped(e.to_string());
                            }
                        }
                        Ok(Down::Unknown) => tracing::debug!("skipped a frame this version doesn't know"),
                        Ok(frame) => {
                            if down.send(frame).await.is_err() {
                                return Ended::Shutdown;
                            }
                        }
                        Err(e) => tracing::warn!(error = %e, "skipped a frame that isn't the protocol"),
                    },
                    Some(Ok(Message::Binary(bytes))) => match Down::from_binary(&bytes) {
                        Some(frame) => {
                            if down.send(frame).await.is_err() {
                                return Ended::Shutdown;
                            }
                        }
                        None => tracing::warn!("skipped a binary frame that isn't the protocol"),
                    },
                    Some(Ok(Message::Close(_))) | None => return Ended::Dropped("Core closed it".into()),
                    Some(Ok(_)) => {}
                    Some(Err(e)) => return Ended::Dropped(e.to_string()),
                }
            }
            frame = up.recv() => match frame {
                Some(frame) => {
                    if let Err(e) = send(&mut socket, &frame).await {
                        return Ended::Dropped(e.to_string());
                    }
                }
                None => {
                    let _ = socket.close(None).await;
                    return Ended::Shutdown;
                }
            },
            _ = ping.tick() => {
                if heard.elapsed() > SILENT_FOR {
                    return Ended::Dropped(format!("nothing from Core for {} s", SILENT_FOR.as_secs()));
                }
                if let Err(e) = socket.send(Message::Ping(Vec::new().into())).await {
                    return Ended::Dropped(e.to_string());
                }
            }
        }
    }
}

async fn send(socket: &mut Socket, frame: &Up) -> Result<(), tungstenite::Error> {
    if let Some(bytes) = frame.to_binary() {
        return socket.send(Message::binary(bytes)).await;
    }
    let text = serde_json::to_string(frame).map_err(|e| tungstenite::Error::Io(e.into()))?;
    socket.send(Message::text(text)).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn link_urls_follow_the_core_scheme() {
        assert_eq!(
            link_url("https://core.example").unwrap(),
            "wss://core.example/api/runner/link"
        );
        assert_eq!(
            link_url("http://127.0.0.1:7420").unwrap(),
            "ws://127.0.0.1:7420/api/runner/link"
        );
    }

    #[test]
    fn backoff_grows_to_its_cap_with_jitter() {
        let backoff = Backoff::default();
        let first = backoff.wait(0);
        assert!(
            first >= Duration::from_millis(250) && first <= Duration::from_millis(500),
            "{first:?}"
        );
        for failures in [10, 40, u32::MAX] {
            let wait = backoff.wait(failures);
            assert!(
                wait >= Duration::from_secs(15) && wait <= Duration::from_secs(30),
                "{wait:?}"
            );
        }
    }
}
