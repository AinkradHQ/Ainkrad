//! `ainkrad machine run`: what the machine service runs. It keeps the link to Core up until
//! it is stopped (Ctrl-C, SIGTERM) or removed from Core.

use ainkrad_protocol::link::{Down, Up};
use tokio::signal::unix::{SignalKind, signal};
use tokio::sync::mpsc;

use crate::join::platform;
use crate::link::{self, Backoff, Stopped};
use crate::state::State;
use crate::{Error, Result};

/// Runs the machine until it is stopped or removed from Core.
pub fn run(state: &State) -> Result<()> {
    let credentials = state.credentials()?.ok_or(Error::NotJoined)?;
    state.config()?; // a damaged config should stop the service now, not at the first session
    let io = |source| Error::Io {
        path: state.dir().to_owned(),
        source,
    };
    let runtime = tokio::runtime::Runtime::new().map_err(io)?;

    runtime.block_on(async {
        let mut terminate = signal(SignalKind::terminate()).map_err(io)?;
        let (down, mut from_core) = mpsc::channel::<Down>(256);
        // Sessions (next tasks) send through `_to_core`; holding it keeps the channel open.
        let (_to_core, up) = mpsc::channel::<Up>(256);
        tokio::spawn(async move {
            while let Some(frame) = from_core.recv().await {
                // Frames can carry logins and tokens: log the type only.
                tracing::debug!(
                    frame = frame_type(&frame),
                    "no sessions yet to take this frame"
                );
            }
        });
        let hello = || Up::Hello {
            version: env!("CARGO_PKG_VERSION").to_owned(),
            platform: platform(),
            agents: Vec::new(),
            sessions: Vec::new(),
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
        Down::SessionDiff { .. } => "session.diff",
        Down::Ping => "ping",
        Down::Unknown => "unknown",
    }
}
