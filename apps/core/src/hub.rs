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

use ainkrad_protocol::link::{Down, Up};
use axum::extract::ws::{Message, WebSocket};
use laravel::container::singleton;
use laravel::db;
use laravel::model::update;
use tokio::sync::mpsc;
use tokio::time::{Instant, interval, timeout};

use crate::event_log;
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
    let (link, mut frames) = hub.open(&device.id);
    let mut device = device;
    if let Err(error) = online(&mut device, hello).await {
        tracing::error!(runner = %device.id, %error, "couldn't mark the machine online");
        hub.close(&device.id, link);
        return;
    }
    tracing::info!(runner = %device.id, name = %device.name, "machine linked");

    let welcome = Down::Welcome {
        runner_id: device.id.clone().into(),
        ack: Vec::new(),
    };
    let mut why = "the machine closed it";
    if send(&mut socket, &welcome).await.is_ok() && send_starts(&mut socket, &device.id).await {
        why = relay(&mut socket, &mut frames).await;
    }
    let _ = socket.send(Message::Close(None)).await;
    tracing::info!(runner = %device.id, why, "link ended");

    if hub.close(&device.id, link)
        && let Err(error) = offline(device).await
    {
        tracing::error!(%error, "couldn't mark the machine offline");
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
    for start in &starts {
        if send(socket, start).await.is_err() {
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
async fn relay(socket: &mut WebSocket, frames: &mut mpsc::Receiver<Down>) -> &'static str {
    let mut ping = interval(PING_EVERY);
    let mut heard = Instant::now();
    loop {
        tokio::select! {
            frame = socket.recv() => {
                heard = Instant::now();
                match frame {
                    Some(Ok(Message::Text(text))) => match serde_json::from_str::<Up>(&text) {
                        Ok(Up::Pong | Up::Unknown) => {}
                        // Sessions arrive in the next tasks; until then their frames are skipped.
                        Ok(_) => tracing::debug!("skipped a frame Core doesn't handle yet"),
                        Err(error) => tracing::warn!(%error, "skipped a frame that isn't the protocol"),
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

async fn send(socket: &mut WebSocket, frame: &Down) -> Result<(), axum::Error> {
    let text = serde_json::to_string(frame).map_err(axum::Error::new)?;
    socket.send(Message::text(text)).await
}

/// Stores what the machine reported and records `runner.online`.
async fn online(device: &mut Device, hello: Up) -> laravel::Result<()> {
    let Up::Hello {
        version,
        platform,
        agents,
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
            last_seen_at: Some(laravel::now().timestamp())
        })
        .await?;
        event_log::append("runner.online", &device.id, device.to_runner(true)).await?;
        Ok(())
    })
    .await
}

/// Records when Core last heard from the machine, and `runner.offline`.
async fn offline(mut device: Device) -> laravel::Result<()> {
    db::transaction(async |_| {
        update!(device {
            last_seen_at: Some(laravel::now().timestamp())
        })
        .await?;
        event_log::append("runner.offline", &device.id, device.to_runner(false)).await?;
        Ok(())
    })
    .await
}
