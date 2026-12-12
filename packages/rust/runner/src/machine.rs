//! `ainkrad machine run`: what the machine service runs. It keeps the link to Core up until
//! it is stopped (Ctrl-C, SIGTERM) or removed from Core.

use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use ainkrad_protocol::link::{Down, Up};
use tokio::signal::unix::{SignalKind, signal};
use tokio::sync::mpsc;

use crate::agents;
use crate::join::platform;
use crate::link::{self, Backoff, Stopped};
use crate::session::Sessions;
use crate::state::State;
use crate::{Error, Result};

/// Runs the machine until it is stopped or removed from Core.
pub fn run(state: &State) -> Result<()> {
    let credentials = state.credentials()?.ok_or(Error::NotJoined)?;
    // A damaged config stops the service now, not at the first session.
    let config = state.config()?;
    let io = |source| Error::Io {
        path: state.dir().to_owned(),
        source,
    };
    let runtime = tokio::runtime::Runtime::new().map_err(io)?;

    runtime.block_on(async {
        let mut terminate = signal(SignalKind::terminate()).map_err(io)?;
        let (down, mut from_core) = mpsc::channel::<Down>(256);
        let (to_core, up) = mpsc::channel::<Up>(256);
        // Checked before connecting, so the first hello already says which agents work. Later
        // checks reach Core with the next hello, after a reconnect.
        let dir = state.dir().to_owned();
        let found = tokio::select! {
            found = agents::probe_all(&config, &dir) => found,
            _ = tokio::signal::ctrl_c() => return Ok(()),
            _ = terminate.recv() => return Ok(()),
        };
        let ready = Arc::new(Mutex::new(found));
        let latest = Arc::clone(&ready);
        let probed = config.clone();
        tokio::spawn(async move {
            let mut every = tokio::time::interval(Duration::from_secs(600));
            every.tick().await;
            loop {
                every.tick().await;
                let found = agents::probe_all(&probed, &dir).await;
                *latest.lock().unwrap_or_else(PoisonError::into_inner) = found;
            }
        });
        // The same count the sessions use, so Core never plans on a slot this machine lacks.
        let slots = u32::try_from(config.max_sessions.max(1)).ok();
        let mut sessions = Sessions::new(state.dir(), config, &credentials.token, to_core);
        let outbox = sessions.outbox();
        tokio::spawn(async move {
            while let Some(frame) = from_core.recv().await {
                // Frames can carry logins and tokens: log the type only.
                tracing::info!(frame = frame_type(&frame), "frame from Core");
                sessions.handle(frame);
            }
        });
        let hello = || Up::Hello {
            version: env!("CARGO_PKG_VERSION").to_owned(),
            platform: platform(),
            agents: ready.lock().unwrap_or_else(PoisonError::into_inner).clone(),
            sessions: outbox.marks(),
            slots,
        };
        let stopped = tokio::select! {
            linked = link::run(&credentials, hello, down, up, Backoff::default()) => linked?,
            _ = tokio::signal::ctrl_c() => Stopped::Shutdown,
            _ = terminate.recv() => Stopped::Shutdown,
        };
        match stopped {
            Stopped::Shutdown => Ok(()),
            Stopped::Revoked => Err(Error::Revoked {
                core: credentials.core_url.clone(),
                dir: state.dir().to_owned(),
            }),
        }
    })
}

fn frame_type(frame: &Down) -> &'static str {
    match frame {
        Down::Welcome { .. } => "welcome",
        Down::Ack(_) => "ack",
        Down::SessionStart(_) => "session.start",
        Down::SessionPrompt { .. } => "session.prompt",
        Down::SessionAnswer { .. } => "session.answer",
        Down::SessionCancel { .. } => "session.cancel",
        Down::SessionEnd { .. } => "session.end",
        Down::SessionMode { .. } => "session.mode",
        Down::SessionConfig { .. } => "session.config",
        Down::SessionDiff { .. } => "session.diff",
        Down::SessionPush { .. } => "session.push",
        Down::SessionBranch { .. } => "session.branch",
        Down::SessionRevert { .. } => "session.revert",
        Down::SessionFiles { .. } => "session.files",
        Down::SessionRewind { .. } => "session.rewind",
        Down::Ping => "ping",
        Down::Unknown => "unknown",
    }
}
