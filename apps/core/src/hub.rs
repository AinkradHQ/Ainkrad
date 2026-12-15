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
use laravel::db;
use laravel::model::update;
use tokio::sync::{mpsc, oneshot};
use tokio::time::{Instant, interval, timeout};

use crate::event_log;
use crate::http::errors::problem;
use crate::models::Device;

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
        && send_starts(&mut socket, &device.id).await
    {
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

/// Sends the starts the machine missed while it was away; `false` if the link broke.
async fn send_starts(socket: &mut WebSocket, runner: &str) -> bool {
    let starts = match crate::sessions::pending_starts(runner).await {
        Ok(starts) => starts,
        Err(error) => {
            tracing::error!(%runner, %error, "couldn't read the machine's pending starts");
            return true;
        }
    };
    send_all(socket, &starts).await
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
        Up::TermExit(exit) => crate::terminals::exited(runner, exit).await,
        Up::TermOpened(opened) => crate::terminals::opened(runner, opened).await,
        frame @ (Up::TermOutput(_) | Up::TermReplay(_) | Up::TermLine { .. }) => {
            crate::terminals::relay_frame(hub, runner, frame).await
        }
        Up::Pong | Up::Unknown => Ok(()),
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

/// Asks the linked machine to run `slots` sessions at once. It says hello again with the count
/// before it answers, so the machine comes back as stored from that hello.
pub async fn set_slots(device: Device, slots: u32) -> laravel::Result<Device> {
    let hub = laravel::resolve::<Hub>().await?;
    let reply = hub
        .request(&device.id, |req| Down::RunnerSlots { req, slots })
        .await
        .map_err(|why| match why {
            NoReply::Offline => problem(503, "That machine isn't connected."),
            NoReply::Timeout => problem(504, "The machine didn't answer in time. Try again."),
        })?;
    if !reply.ok {
        tracing::warn!(runner = %device.id, error = ?reply.error, "the machine couldn't change its slots");
        return Err(problem(409, "The machine couldn't save its slots."));
    }
    Device::find(&device.id)
        .await?
        .ok_or_else(|| problem(404, "Machine not found."))
}

/// Stores what the machine reported and records `runner.online`.
async fn online(device: &mut Device, hello: Up) -> laravel::Result<()> {
    let Up::Hello {
        version,
        platform,
        agents,
        slots,
        ..
    } = hello
    else {
        unreachable!("first_frame returns only hello");
    };
    let agents = serde_json::to_value(agents).ok();
    db::transaction(async |_| {
        // Revoked between the upgrade and hello: its link must not come up.
        let live =
            Device::first_where(Device::id.eq(&device.id) & Device::revoked_at.is_null()).await?;
        if live.is_none() {
            return Err(laravel::Error::msg(
                "the machine was revoked before it said hello",
            ));
        }
        update!(device {
            version: Some(version),
            platform,
            agents,
            slots: slots.and_then(|n| i32::try_from(n).ok()),
            last_seen_at: Some(laravel::now().timestamp())
        })
        .await?;
        event_log::append("runner.online", &device.id, device.to_runner(true)).await?;
        Ok(())
    })
    .await
}

/// Records when Core last heard from the machine, and `runner.offline`. A revoked machine says nothing: its
/// `device.revoked` already took it off every list, and a late `runner.offline` would put it back. The row is locked
/// first, so a revoke committing meanwhile is seen here; the event carries the row as it is now (a rename while linked).
pub async fn offline(device: Device) -> laravel::Result<()> {
    db::transaction(async |_| {
        let live: Option<String> = db::table("devices")
            .filter(db::col("id").eq(&device.id) & db::col("revoked_at").is_null())
            .lock_for_update()
            .value("id")
            .await?;
        if live.is_none() {
            return Ok(());
        }
        let Some(mut device) = Device::find(&device.id).await? else {
            return Ok(());
        };
        update!(device {
            last_seen_at: Some(laravel::now().timestamp())
        })
        .await?;
        event_log::append("runner.offline", &device.id, device.to_runner(false)).await?;
        Ok(())
    })
    .await
}
