//! What is typed into a terminal, and its turn-taking with the idle close: a writer thread types
//! the bytes (Core's and this computer's alike), and [`Gate::close_if`] holds the same lock, so
//! no command can start between "it is idle" and "it is closed".

use std::io::Write;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock, PoisonError, mpsc};
use std::time::{Duration, Instant};

use rustix::process::Pid;

use super::session::{self, Others};

/// Input this recent may not have started its command yet: the shell counts as busy.
const QUIET: Duration = Duration::from_secs(2);

/// The way in to one terminal.
#[derive(Clone)]
pub(crate) struct Input {
    /// Unbounded, never dropping a keystroke: Core paces its input, and the only other is this computer's own viewer.
    bytes: mpsc::Sender<Vec<u8>>,
    pub(super) gate: Arc<Gate>,
}

impl Input {
    /// Starts the writer thread, which types into `writer`, the terminal of `shell`, what is
    /// sent here.
    pub(super) fn start(mut writer: Box<dyn Write + Send>, shell: Pid) -> Self {
        let (bytes, typed) = mpsc::channel::<Vec<u8>>();
        let gate = Arc::new(Gate::default());
        let turn = Arc::clone(&gate);
        std::thread::spawn(move || {
            while let Ok(data) = typed.recv() {
                let wrote = turn.write(
                    || session::others(shell),
                    || writer.write_all(&data).and_then(|()| writer.flush()),
                );
                if wrote.is_err() {
                    break;
                }
            }
        });
        Self { bytes, gate }
    }

    /// Queues `data` to be typed; `false` once the terminal takes no more. Never blocks.
    pub(crate) fn send(&self, data: Vec<u8>) -> bool {
        self.gate.touch();
        self.bytes.send(data).is_ok()
    }
}

#[derive(Default)]
pub(super) struct Gate {
    /// Held while bytes are typed and while the shell is checked and closed.
    turn: Mutex<()>,
    closed: AtomicBool,
    /// When input last arrived or was typed; on its own lock, so arriving never waits for a
    /// write the shell isn't reading.
    touched: Mutex<Option<Instant>>,
    /// What ran beside the shell just before the first bytes were typed: its own startup, which
    /// is no one's work. Unset until something is typed.
    startup: OnceLock<Others>,
}

impl Gate {
    fn touched(&self) -> std::sync::MutexGuard<'_, Option<Instant>> {
        self.touched.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn touch(&self) {
        *self.touched() = Some(Instant::now());
    }

    /// Runs `write`, unless the terminal was closed: then the bytes are dropped. Before the
    /// first bytes, `beside` says what runs beside the shell, which is kept as its startup.
    fn write(
        &self,
        beside: impl FnOnce() -> Others,
        write: impl FnOnce() -> std::io::Result<()>,
    ) -> std::io::Result<()> {
        let _turn = self.turn.lock().unwrap_or_else(PoisonError::into_inner);
        if self.closed() {
            return Ok(());
        }
        // ponytail: read under the lock with no time limit, as the close's own read is; a limit
        // if `ps` ever hangs.
        self.startup.get_or_init(beside);
        let wrote = write();
        self.touch();
        wrote
    }

    /// Closes the terminal to input if none came within [`QUIET`] and `idle` says so, as one
    /// step; answers whether it did. `idle` gets the shell's startup: `None` while nothing has
    /// been typed.
    pub(super) fn close_if(&self, idle: impl FnOnce(Option<&Others>) -> bool) -> bool {
        let _turn = self.turn.lock().unwrap_or_else(PoisonError::into_inner);
        let recent = || self.touched().is_some_and(|at| at.elapsed() < QUIET);
        // Asked again after `idle`, which takes a moment: input queued meanwhile keeps it too.
        let close = !recent() && idle(self.startup.get()) && !recent();
        if close {
            self.closed.store(true, Ordering::SeqCst);
        }
        close
    }

    /// Whether it was closed for being idle.
    pub(super) fn closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn input_just_before_the_close_keeps_the_shell() {
        let gate = Gate::default();
        gate.write(Vec::new, || Ok(())).unwrap();
        assert!(!gate.close_if(|_| true));
        assert!(!gate.closed());
    }

    #[test]
    fn what_ran_before_the_first_bytes_is_kept_once() {
        let gate = Gate::default();
        assert!(!gate.close_if(|startup| startup.is_some()));
        let helper = (Pid::from_raw(7).unwrap(), None);
        // Asked before the bytes go in: after, what they started would count as startup.
        let typed = std::cell::Cell::new(false);
        let beside = || {
            assert!(!typed.get(), "asked after the first bytes were typed");
            vec![helper]
        };
        gate.write(beside, || {
            typed.set(true);
            Ok(())
        })
        .unwrap();
        gate.write(|| panic!("asked again after the first bytes"), || Ok(()))
            .unwrap();
        *gate.touched() = None;
        assert!(gate.close_if(|startup| startup == Some(&vec![helper])));
    }

    #[test]
    fn input_after_the_close_is_dropped() {
        let gate = Gate::default();
        assert!(gate.close_if(|_| true));
        gate.write(Vec::new, || panic!("typed into a closed terminal"))
            .unwrap();
    }
}
