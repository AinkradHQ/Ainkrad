//! The hub: the machines linked to Core right now, one live link each.
//!
//! A machine opens `GET /api/runner/link` (a WebSocket) and says `hello` first; Core stores what
//! it reports, marks it online (`runner.online`), and answers `welcome`. Frames for a machine go
//! through its link's channel. A new link from the same machine replaces the old one, and
//! revoking the machine ends its link at once. When a link ends, the machine is offline
//! (`runner.offline`).

use std::collections::HashMap;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use ainkrad_protocol::link::{Down, REPLY_WITHIN, Up};
use axum::extract::ws::{Message, WebSocket};
use laravel::container::singleton;
use tokio::sync::{mpsc, oneshot};
use tokio::time::{Instant, interval, timeout};

use crate::models::Device;

mod presence;

use presence::online;
pub use presence::{install_agent, offline, set_slots, update_state};

/// The first frame, `hello`, must come this soon.
const HELLO_WITHIN: Duration = Duration::from_secs(10);
/// Core pings every machine this often.
const PING_EVERY: Duration = Duration::from_secs(20);
/// A link silent this long is dead.
const SILENT_FOR: Duration = Duration::from_secs(60);

/// The live links, by device id.
#[derive(Default)]
pub struct Hub {
    links: Mutex<HashMap<String, Link>>,
    next: AtomicU64,
    /// Requests waiting for the machine's `reply`, by `req`.
    pending: Mutex<HashMap<u64, oneshot::Sender<Reply>>>,
    /// How long [`Hub::request`] waits, in milliseconds; 0 is [`REPLY_WITHIN`].
    reply_within: AtomicU64,
}

/// A machine's answer to a request.
pub struct Reply {
    pub ok: bool,
    pub data: Option<serde_json::Value>,
    pub error: Option<String>,
    pub code: Option<ainkrad_protocol::link::ReplyError>,
}

/// Why a request got no reply.
pub enum NoReply {
    /// The machine isn't linked.
    Offline,
    /// It didn't answer within [`REPLY_WITHIN`].
    Timeout,
}

struct Link {
    /// Tells this link apart from the one that replaced it.
    id: u64,
    frames: mpsc::Sender<Down>,
}

#[singleton]
async fn hub() -> laravel::Result<Hub> {
    Ok(Hub::default())
}

impl Hub {
    /// Whether the machine is linked now.
    pub fn online(&self, runner: &str) -> bool {
        self.lock().contains_key(runner)
    }

    /// Sends a frame to the machine. `false` if it isn't linked.
    pub async fn send(&self, runner: &str, frame: Down) -> bool {
        let frames = self.lock().get(runner).map(|link| link.frames.clone());
        match frames {
            Some(frames) => frames.send(frame).await.is_ok(),
            None => false,
        }
    }

    /// Sends a frame now if the link's queue has room; for callers inside the link's own loop.
    pub fn try_send(&self, runner: &str, frame: Down) -> bool {
        let frames = self.lock().get(runner).map(|link| link.frames.clone());
        frames.is_some_and(|frames| frames.try_send(frame).is_ok())
    }

    /// Sends the frame `make` builds with a fresh `req`, and waits for the machine's reply.
    pub async fn request(
        &self,
        runner: &str,
        make: impl FnOnce(u64) -> Down,
    ) -> Result<Reply, NoReply> {
        let within = match self.reply_within.load(Ordering::Relaxed) {
            0 => REPLY_WITHIN,
            ms => Duration::from_millis(ms),
        };
        self.request_within(runner, within, make).await
    }

    /// Waits `within` for a reply instead of [`REPLY_WITHIN`], so a test of a machine that
    /// never answers needn't wait ten seconds.
    pub fn set_reply_within(&self, within: Duration) {
        let ms = u64::try_from(within.as_millis()).unwrap_or(u64::MAX).max(1);
        self.reply_within.store(ms, Ordering::Relaxed);
    }

    /// As [`Hub::request`], waiting up to `within` for slow work such as a push.
    pub async fn request_within(
        &self,
        runner: &str,
        within: Duration,
        make: impl FnOnce(u64) -> Down,
    ) -> Result<Reply, NoReply> {
        let req = self.next.fetch_add(1, Ordering::Relaxed);
        let (answer, reply) = oneshot::channel();
        self.waiting().insert(req, answer);
        let result = if self.send(runner, make(req)).await {
            match timeout(within, reply).await {
                Ok(Ok(reply)) => Ok(reply),
                _ => Err(NoReply::Timeout),
            }
        } else {
            Err(NoReply::Offline)
        };
        self.waiting().remove(&req);
        result
    }

    /// Hands a machine's reply to the request waiting for it.
    fn resolve(&self, req: u64, reply: Reply) {
        if let Some(answer) = self.waiting().remove(&req) {
            let _ = answer.send(reply);
        }
    }

    fn waiting(&self) -> std::sync::MutexGuard<'_, HashMap<u64, oneshot::Sender<Reply>>> {
        self.pending
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Ends the machine's link, if it has one. Its link task sees its channel close.
    pub fn cut(&self, runner: &str) {
        self.lock().remove(runner);
    }

    /// Registers a new link, replacing (and so ending) any older one.
    fn open(&self, runner: &str) -> (u64, mpsc::Receiver<Down>) {
        let (frames, receiver) = mpsc::channel(256);
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        self.lock().insert(runner.to_owned(), Link { id, frames });
        (id, receiver)
    }

    /// Forgets link `id`. Returns whether the machine is now offline: `false` only when a newer
    /// link replaced this one (a link [`cut`](Self::cut) is already forgotten, and offline).
    fn close(&self, runner: &str, id: u64) -> bool {
        let mut links = self.lock();
        match links.get(runner) {
            Some(link) if link.id != id => false,
            Some(_) => {
                links.remove(runner);
                true
            }
            None => true,
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, Link>> {
        // The map stays consistent even if a holder panicked: every change is one call.
        self.links
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
}

/// Runs one machine's link until it ends.
pub async fn serve(mut socket: WebSocket, device: Device) {
    let Some(hello) = timeout(HELLO_WITHIN, first_frame(&mut socket))
        .await
        .ok()
        .flatten()
    else {
        tracing::info!(runner = %device.id, "link closed: no hello");
        let _ = socket.send(Message::Close(None)).await;
        return;
    };
    let hub = match laravel::resolve::<Hub>().await {
        Ok(hub) => hub,
        Err(error) => return tracing::error!(%error, "no hub"),
    };
    let (marks, terminals) = match &hello {
        Up::Hello {
            sessions,
            terminals,
            ..
        } => (sessions.clone(), terminals.clone()),
        _ => (Vec::new(), Vec::new()),
    };
    // Before the link opens, so no terminal opened meanwhile is taken for one the machine lost.
    let closes = crate::terminals::on_hello(&device.id, &terminals)
        .await
        .unwrap_or_else(|error| {
            tracing::error!(runner = %device.id, %error, "couldn't match the machine's terminals");
            Vec::new()
        });
    let (link, mut frames) = hub.open(&device.id);
    let mut device = device;
    if let Err(error) = online(&mut device, hello).await {
        tracing::error!(runner = %device.id, %error, "couldn't mark the machine online");
        hub.close(&device.id, link);
        return;
    }
    tracing::info!(runner = %device.id, name = %device.name, "machine linked");

    let (ack, ends) = match crate::session_updates::on_hello(&device.id, &marks).await {
        Ok(found) => found,
        Err(error) => {
            tracing::error!(runner = %device.id, %error, "couldn't read the machine's sessions");
            (Vec::new(), Vec::new())
        }
    };
    let welcome = Down::Welcome {
        runner_id: device.id.clone().into(),
        ack,
    };
    let mut why = "the machine closed it";
    if send(&mut socket, &welcome).await.is_ok()
        && send_all(&mut socket, &ends).await
        && send_all(&mut socket, &closes).await
    {
        send_starts(device.id.clone());
        why = relay(&mut socket, &mut frames, &hub, &device.id).await;
    }
    let _ = socket.send(Message::Close(None)).await;
    tracing::info!(runner = %device.id, why, "link ended");

    if hub.close(&device.id, link) {
        if let Err(error) = crate::terminals::offline(&device.id).await {
            tracing::error!(%error, "couldn't mark the machine's terminals offline");
        }
        if let Err(error) = offline(device).await {
            tracing::error!(%error, "couldn't mark the machine offline");
        }
    }
}

/// Sends the starts the machine missed while it was away. Off the link's own loop: building one
/// can wait on GitHub, and a machine that hears no ping meanwhile drops the link.
fn send_starts(runner: String) {
    laravel::task::spawn(async move {
        if let Err(error) = crate::sessions::send_pending_starts(&runner).await {
            tracing::error!(%runner, %error, "couldn't send the machine its pending starts");
        }
    });
}

async fn send_all(socket: &mut WebSocket, frames: &[Down]) -> bool {
    for frame in frames {
        if send(socket, frame).await.is_err() {
            return false;
        }
    }
    true
}

/// The first text frame, if it is `hello`.
async fn first_frame(socket: &mut WebSocket) -> Option<Up> {
    loop {
        match socket.recv().await? {
            Ok(Message::Text(text)) => {
                return serde_json::from_str::<Up>(&text)
                    .ok()
                    .filter(|up| matches!(up, Up::Hello { .. }));
            }
            Ok(Message::Close(_)) | Err(_) => return None,
            Ok(_) => {}
        }
    }
}

/// Frames both ways until the link ends; returns why it ended.
async fn relay(
    socket: &mut WebSocket,
    frames: &mut mpsc::Receiver<Down>,
    hub: &Hub,
    runner: &str,
) -> &'static str {
    let mut ping = interval(PING_EVERY);
    // The machine cleans its old workspaces with Core's GitHub tokens, once a day: checked
    // shortly after it links, then hourly.
    let first = Instant::now() + crate::machine_clean::FIRST_CHECK;
    let mut clean = tokio::time::interval_at(first, crate::machine_clean::CHECK_EVERY);
    // Machines follow Core to its version: checked once the machine has said hello, then hourly.
    let mut update = tokio::time::interval_at(
        Instant::now() + crate::machine_update::FIRST_CHECK,
        crate::machine_update::CHECK_EVERY,
    );
    let mut heard = Instant::now();
    loop {
        tokio::select! {
            frame = socket.recv() => {
                heard = Instant::now();
                match frame {
                    Some(Ok(Message::Text(text))) => match serde_json::from_str::<Up>(&text) {
                        Ok(up) => {
                            if let Some(ack) = take(up, hub, runner).await
                                && send(socket, &Down::Ack(ack)).await.is_err()
                            {
                                return "the connection broke";
                            }
                        }
                        Err(error) => tracing::warn!(%error, "skipped a frame that isn't the protocol"),
                    },
                    Some(Ok(Message::Binary(bytes))) => match Up::from_binary(&bytes) {
                        Some(up) => {
                            take(up, hub, runner).await;
                        }
                        None => tracing::warn!("skipped a binary frame that isn't the protocol"),
                    },
                    Some(Ok(Message::Close(_))) | None => return "the machine closed it",
                    Some(Ok(_)) => {}
                    Some(Err(_)) => return "the connection broke",
                }
            }
            frame = frames.recv() => match frame {
                Some(frame) => {
                    if send(socket, &frame).await.is_err() {
                        return "the connection broke";
                    }
                }
                None => return "replaced by a newer link, or the machine was removed",
            },
            _ = clean.tick() => match crate::machine_clean::due(runner).await {
                Ok(Some(frame)) => {
                    if send(socket, &frame).await.is_err() {
                        return "the connection broke";
                    }
                }
                Ok(None) => {}
                Err(error) => tracing::warn!(%runner, %error, "couldn't check the machine's clean"),
            },
            _ = update.tick() => match crate::machine_update::due(runner).await {
                Ok(Some(frame)) => {
                    if send(socket, &frame).await.is_err() {
                        return "the connection broke";
                    }
                }
                Ok(None) => {}
                Err(error) => tracing::warn!(%runner, %error, "couldn't check the machine's update"),
            },
            _ = ping.tick() => {
                if heard.elapsed() > SILENT_FOR {
                    return "the machine went silent";
                }
                if send(socket, &Down::Ping).await.is_err() {
                    return "the connection broke";
                }
            }
        }
    }
}

/// Acts on one frame from the machine; returns the ack to send for stored rows.
async fn take(up: Up, hub: &Hub, runner: &str) -> Option<ainkrad_protocol::link::Ack> {
    let result = match up {
        Up::SessionEvents { session_id, events } => {
            return crate::session_updates::ingest(runner, session_id.as_str(), events)
                .await
                .unwrap_or_else(|error| {
                    // No ack: the machine keeps the rows and sends them again.
                    tracing::error!(%runner, %error, "couldn't store a session's rows");
                    None
                });
        }
        Up::SessionState {
            session_id,
            state,
            error,
        } => {
            crate::session_updates::machine_state(
                runner,
                session_id.as_str(),
                &state,
                error.as_deref(),
            )
            .await
        }
        Up::Reply {
            req,
            ok,
            data,
            error,
            code,
        } => {
            hub.resolve(
                req,
                Reply {
                    ok,
                    data,
                    error,
                    code,
                },
            );
            Ok(())
        }
        // Said again on a live link when what it reports changed, like its slots.
        hello @ Up::Hello { .. } => match Device::find(runner).await {
            Ok(Some(mut device)) => online(&mut device, hello).await,
            Ok(None) => Ok(()),
            Err(error) => Err(error),
        },
        // Minting asks GitHub: not on the link's own loop, which carries the pings.
        Up::SessionGitHub { session_id } => {
            let runner = runner.to_owned();
            laravel::task::spawn(async move {
                if let Err(error) = crate::github::refresh(&runner, session_id.as_str()).await {
                    tracing::warn!(%runner, %error, "couldn't send a session a new GitHub token");
                }
            });
            Ok(())
        }
        Up::TermExit(exit) => crate::terminals::exited(runner, exit).await,
        Up::TermOpened(opened) => crate::terminals::opened(runner, opened).await,
        Up::TermConnected(connected) => crate::hosts::logged_in(runner, connected).await,
        frame @ (Up::TermOutput(_) | Up::TermReplay(_) | Up::TermLine { .. }) => {
            crate::terminals::relay_frame(hub, runner, frame).await
        }
        Up::RunnerUpdate(update) => update_state(runner, update).await,
        Up::Pong {
            free_memory_mb: Some(free),
            low_memory,
        } => presence::memory(runner, free, low_memory.unwrap_or(false)).await,
        Up::Pong { .. } | Up::Unknown => Ok(()),
    };
    if let Err(error) = result {
        tracing::error!(%runner, %error, "couldn't apply a frame from the machine");
    }
    None
}

async fn send(socket: &mut WebSocket, frame: &Down) -> Result<(), axum::Error> {
    if let Some(bytes) = frame.to_binary() {
        return socket.send(Message::binary(bytes)).await;
    }
    let text = serde_json::to_string(frame).map_err(axum::Error::new)?;
    socket.send(Message::text(text)).await
}
