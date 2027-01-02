//! `ainkrad machine run`: what the machine service runs. It keeps the link to Core up until
//! it is stopped (Ctrl-C, SIGTERM) or removed from Core.

use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::Duration;

use std::collections::BTreeMap;

use ainkrad_protocol::link::{Down, Up};
use ainkrad_redact::Redactor;
use tokio::signal::unix::{SignalKind, signal};
use tokio::sync::mpsc;

use crate::agents::{self, AgentList};
use crate::join::platform;
use crate::link::{self, Backoff, Stopped};
use crate::session::Sessions;
use crate::state::{AgentConfig, State};
use crate::terminal::Terminals;
use crate::{Error, Result};
use crate::{hosts, tools};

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
        let (down, from_core) = mpsc::channel::<Down>(256);
        let (to_core, up) = mpsc::channel::<Up>(256);
        // The link comes up at once, each agent "Checking…" until its check below: checking first kept
        // the machine offline for as long as every check took, minutes on a slow server or an npx
        // download (an e2e restart waited 60 s for Codex's).
        let dir = state.dir().to_owned();
        let agents = Arc::new(AgentList::new(agents::checking(&config)));
        let probed = config.clone();
        // The same count the sessions use, so Core never plans on a slot this machine lacks.
        let slots = Arc::new(AtomicU32::new(
            u32::try_from(config.max_sessions.max(1)).unwrap_or(1),
        ));
        let agent_configs = config.agents.clone();
        let sessions = Sessions::new(state.dir(), config, &credentials.token, to_core.clone());
        let outbox = sessions.outbox();
        let terminals = Terminals::new(state.dir(), Terminals::login_shell(), to_core.clone());
        let running = terminals.clone();
        let usage = terminals.clone();
        tokio::spawn(async move { usage.report_usage().await });
        let local = crate::terminal::local::serve(
            terminals.clone(),
            state.clone(),
            credentials.device_id.to_string(),
        );
        tokio::spawn(async move {
            if let Err(error) = local.await {
                tracing::warn!(%error, "terminals on this computer go through Core: no local viewers");
            }
        });
        let said = Arc::clone(&slots);
        let listed = Arc::clone(&agents);
        let memory_mb = crate::join::memory_mb();
        let hello = Arc::new(move || Up::Hello {
            version: env!("CARGO_PKG_VERSION").to_owned(),
            platform: platform(),
            agents: listed.list(),
            sessions: outbox.marks(),
            slots: Some(said.load(Ordering::SeqCst)),
            memory_mb,
            tools: Some(tools::found()),
            renews_github: Some(true),
            terminals: running.marks(),
            api: Some(ainkrad_protocol::API),
            update: crate::self_update::state(),
        });
        // npx agents download on their first start, which a slow server can't finish inside the check: fetch them
        // first, with no time limit and without holding the hello, then check again and say so. Then every 10 minutes,
        // in the same task, so two checks never overlap.
        let (latest, said_hello, tell) = (Arc::clone(&agents), Arc::clone(&hello), to_core.clone());
        tokio::spawn(async move {
            // One by one, each said as soon as it is known: Claude works without waiting for Codex.
            for (id, agent) in &probed.agents {
                latest.found(agents::probe(id, agent, &dir).await);
                let _ = tell.send(said_hello()).await;
            }
            let since = latest.installs();
            let commands: Vec<Vec<String>> = probed.agents.values().map(|a| a.command.clone()).collect();
            let warmed = tokio::task::spawn_blocking(move || commands.iter().filter(|c| tools::warm_npx(c)).count())
                .await
                .unwrap_or(0);
            // Only when something isn't working yet: another full check would only load a small server again.
            if warmed > 0 && latest.list().iter().any(|agent| !agent.ready && !agent.installing) {
                latest.checked(agents::probe_all(&probed, &dir).await, since);
                let _ = tell.send(said_hello()).await;
            }
            let mut every = tokio::time::interval(Duration::from_secs(600));
            every.tick().await;
            let mut had = tools::found();
            loop {
                every.tick().await;
                let since = latest.installs();
                latest.checked(agents::probe_all(&probed, &dir).await, since);
                // A tool installed since (`gh`) is said without a restart.
                let now = tools::found();
                if now != had {
                    had = now;
                    let _ = tell.send(said_hello()).await;
                }
            }
        });
        let frames = Frames {
            state: state.clone(),
            sessions,
            terminals: terminals.clone(),
            to_core,
            slots,
            agents,
            agent_configs,
        };
        tokio::spawn(frames.take(from_core, Arc::clone(&hello) as Hello));
        let stopped = tokio::select! {
            linked = link::run(&credentials, || hello(), down, up, Backoff::default()) => linked,
            // Each signal sets the flag inside its own future, so it's set before the link drops.
            _ = async { tokio::signal::ctrl_c().await.ok(); crate::session::stopping_now() } => Ok(Stopped::Shutdown),
            _ = async { terminate.recv().await; crate::session::stopping_now() } => Ok(Stopped::Shutdown),
            _ = async { crate::self_update::RESTART.notified().await; crate::session::stopping_now() } => Ok(Stopped::Updated),
        };
        // Terminals end with the machine, however it stops: nothing is left running behind it.
        terminals.end_all();
        let _ = std::fs::remove_file(state.dir().join(crate::terminal::local::FILE));
        match stopped? {
            Stopped::Shutdown => Ok(()),
            Stopped::Updated => Err(Error::Updated),
            Stopped::Revoked => Err(Error::Revoked {
                core: credentials.core_url.clone(),
                dir: state.dir().to_owned(),
            }),
        }
    })
}

/// What the machine says in its hello, as it is now.
type Hello = Arc<dyn Fn() -> Up + Send + Sync>;

/// What takes Core's frames: the sessions, and the machine's own settings.
struct Frames {
    state: State,
    sessions: Sessions,
    terminals: Terminals,
    to_core: mpsc::Sender<Up>,
    /// What `hello` says.
    slots: Arc<AtomicU32>,
    /// The agents `hello` lists, and how each starts.
    agents: Arc<AgentList>,
    agent_configs: BTreeMap<String, AgentConfig>,
}

impl Frames {
    /// Takes every frame until the link's side closes; `hello` is said again when it changes.
    async fn take(mut self, mut from_core: mpsc::Receiver<Down>, hello: Hello) {
        while let Some(frame) = from_core.recv().await {
            // Frames can carry logins and tokens: log the type only. Keystrokes aren't logged.
            match frame {
                Down::TermInput(_) => {}
                Down::TermResize(_) | Down::TermAttach(_) => {
                    tracing::debug!(frame = frame_type(&frame), "frame from Core");
                }
                _ => tracing::info!(frame = frame_type(&frame), "frame from Core"),
            }
            match frame {
                Down::RunnerSlots { req, slots } => {
                    let reply = self.set_slots(req, slots, &hello).await;
                    let _ = self.to_core.send(reply).await;
                }
                Down::AgentInstall { req, agent } => {
                    let reply = self.install(req, agent, &hello).await;
                    let _ = self.to_core.send(reply).await;
                }
                Down::HostCheck { req, host, port } => {
                    let up = self.to_core.clone();
                    tokio::spawn(async move {
                        let _ = up.send(hosts::check(req, &host, port).await).await;
                    });
                }
                Down::HostKeys {
                    req,
                    host,
                    port,
                    trust,
                } => {
                    let up = self.to_core.clone();
                    tokio::spawn(async move {
                        let _ = up.send(hosts::keys(req, &host, port, &trust).await).await;
                    });
                }
                Down::RunnerUpdate { version, url, now } => {
                    crate::self_update::start(
                        version,
                        url,
                        now,
                        self.to_core.clone(),
                        self.sessions.outbox(),
                    );
                }
                Down::WorkspaceClean { github } => {
                    tokio::spawn(crate::workspace::clean_for_core(
                        self.state.dir().to_owned(),
                        github,
                    ));
                }
                frame if frame.is_term() => self.terminals.handle(frame),
                frame => self.sessions.handle(frame),
            }
        }
    }

    /// Keeps the count in `config.toml`, runs that many from now on, and says hello again before
    /// the reply, so Core stores the count first.
    async fn set_slots(&mut self, req: u64, slots: u32, hello: &Hello) -> Up {
        let slots = slots.max(1);
        if let Err(error) = self.state.set_max_sessions(slots as usize) {
            tracing::warn!(%error, "couldn't save the slots");
            return Up::Reply {
                req,
                ok: false,
                data: None,
                error: Some(error.to_string()),
                code: None,
            };
        }
        self.sessions.resize(slots as usize);
        self.slots.store(slots, Ordering::SeqCst);
        let _ = self.to_core.send(hello()).await;
        Up::Reply {
            req,
            ok: true,
            data: None,
            error: None,
            code: None,
        }
    }
}

impl Frames {
    /// Starts installing a missing agent: hello says it is `installing`, the reply follows, and a
    /// hello once it is done says whether it is ready now (or why the install failed).
    async fn install(&self, req: u64, agent: String, hello: &Hello) -> Up {
        let refused = Up::Reply {
            req,
            ok: false,
            data: None,
            error: Some(format!(
                "`{agent}` isn't missing here, or is being installed already."
            )),
            code: None,
        };
        let Some(config) = self.agent_configs.get(&agent).cloned() else {
            return refused;
        };
        if !self.agents.start_installing(&agent) {
            return refused;
        }
        let _ = self.to_core.send(hello()).await;
        let (dir, list, to_core, hello) = (
            self.state.dir().to_owned(),
            Arc::clone(&self.agents),
            self.to_core.clone(),
            Arc::clone(hello),
        );
        tokio::spawn(async move {
            let tools = tools::dir(&dir);
            let id = agent.clone();
            let installed = tokio::task::spawn_blocking(move || tools::install(&id, &tools))
                .await
                .unwrap_or_else(|e| Err(format!("The install stopped: {e}")));
            if let Err(why) = &installed {
                tracing::warn!(agent, error = %why, "couldn't install the agent");
            }
            let mut found = agents::probe(&agent, &config, &dir).await;
            if let Err(why) = installed {
                found.error = Some(Redactor::new().text(&why).into_owned());
            }
            list.installed(found);
            let _ = to_core.send(hello()).await;
        });
        Up::Reply {
            req,
            ok: true,
            data: None,
            error: None,
            code: None,
        }
    }
}

fn frame_type(frame: &Down) -> &'static str {
    match frame {
        Down::Welcome { .. } => "welcome",
        Down::Ack(_) => "ack",
        Down::SessionStart(_) => "session.start",
        Down::SessionPrompt { .. } => "session.prompt",
        Down::SessionAnswer { .. } => "session.answer",
        Down::SessionCancel { .. } => "session.cancel",
        Down::SessionGitHub { .. } => "session.github",
        Down::SessionLogin { .. } => "session.login",
        Down::SessionEnd { .. } => "session.end",
        Down::SessionMode { .. } => "session.mode",
        Down::SessionConfig { .. } => "session.config",
        Down::SessionDiff { .. } => "session.diff",
        Down::SessionPush { .. } => "session.push",
        Down::SessionBranch { .. } => "session.branch",
        Down::SessionRevert { .. } => "session.revert",
        Down::SessionFiles { .. } => "session.files",
        Down::SessionRewind { .. } => "session.rewind",
        Down::RunnerSlots { .. } => "runner.slots",
        Down::RunnerUpdate { .. } => "runner.update",
        Down::AgentInstall { .. } => "agent.install",
        Down::HostCheck { .. } => "host.check",
        Down::HostKeys { .. } => "host.keys",
        Down::SessionTell { .. } => "session.tell",
        Down::WorkspaceClean { .. } => "workspace.clean",
        Down::TermOpen(_) => "term.open",
        Down::TermInput(_) => "term.input",
        Down::TermResize(_) => "term.resize",
        Down::TermSignal { .. } => "term.signal",
        Down::TermClose { .. } => "term.close",
        Down::TermCloseIdle { .. } => "term.close_idle",
        Down::TermAttach(_) => "term.attach",
        Down::Ping => "ping",
        Down::Unknown => "unknown",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::Config;

    #[tokio::test]
    async fn new_slots_are_saved_said_in_a_hello_then_answered() {
        let root = tempfile::tempdir().unwrap();
        let state = State::at(root.path());
        state.ensure_config().unwrap();
        let (to_core, mut sent) = mpsc::channel(8);
        let config = Config {
            max_sessions: 4,
            agents: Default::default(),
        };
        let slots = Arc::new(AtomicU32::new(4));
        let frames = Frames {
            state: state.clone(),
            sessions: Sessions::new(state.dir(), config, "ak_run_secret", to_core.clone()),
            terminals: Terminals::new(state.dir(), "/bin/sh".into(), to_core.clone()),
            to_core,
            slots: Arc::clone(&slots),
            agents: Arc::default(),
            agent_configs: BTreeMap::new(),
        };
        let (down, from_core) = mpsc::channel(8);
        let said = Arc::clone(&slots);
        tokio::spawn(frames.take(
            from_core,
            Arc::new(move || Up::Hello {
                version: "0".into(),
                platform: "test".into(),
                agents: vec![],
                sessions: vec![],
                slots: Some(said.load(Ordering::SeqCst)),
                memory_mb: None,
                tools: None,
                renews_github: None,
                terminals: vec![],
                api: None,
                update: None,
            }),
        ));

        down.send(Down::RunnerSlots { req: 7, slots: 6 })
            .await
            .unwrap();
        assert!(matches!(
            sent.recv().await,
            Some(Up::Hello { slots: Some(6), .. })
        ));
        assert!(matches!(
            sent.recv().await,
            Some(Up::Reply {
                req: 7,
                ok: true,
                ..
            })
        ));
        assert_eq!(state.config().unwrap().max_sessions, 6);

        // A config that can't be read stays as it is, and Core hears why.
        std::fs::write(state.config_path(), "max_sessions = 6\n[agents.x\n").unwrap();
        down.send(Down::RunnerSlots { req: 8, slots: 2 })
            .await
            .unwrap();
        assert!(matches!(
            sent.recv().await,
            Some(Up::Reply {
                req: 8,
                ok: false,
                ..
            })
        ));
        assert_eq!(slots.load(Ordering::SeqCst), 6);
    }
}
