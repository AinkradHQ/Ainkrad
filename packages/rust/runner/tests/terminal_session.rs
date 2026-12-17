//! A terminal's whole session ends with it: background jobs, `nohup` jobs and `( … &)`
//! subshells too, on End, when the machine stops and when the runner unwinds. Run with
//! `/bin/sh`, a real job-control shell.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::time::Duration;

use ainkrad_protocol::api::EndReason;
use ainkrad_protocol::ids::ProjectId;
use ainkrad_protocol::link::Down;
use ainkrad_protocol::link::term::Folder;

#[path = "support/machine.rs"]
mod machine;
use machine::Machine;

fn sh() -> Machine {
    Machine::with("/bin/sh".into(), Duration::from_secs(180))
}

/// Whether a process running `sleep <seconds>` is alive. The `[s]` keeps pgrep from matching
/// its own command line.
fn sleeping(seconds: u32) -> bool {
    let pattern = format!("[s]leep {seconds}");
    std::process::Command::new("pgrep")
        .args(["-f", &pattern])
        .output()
        .is_ok_and(|out| out.status.success())
}

/// Waits until every `sleep <seconds>` is gone; false if one outlives 5 s.
async fn all_gone(seconds: &[u32]) -> bool {
    for _ in 0..100 {
        if !seconds.iter().any(|&s| sleeping(s)) {
            return true;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    false
}

/// Starts `sleep` three ways in `term` and waits until all three run.
async fn leave_jobs(machine: &mut Machine, term: &ainkrad_protocol::ids::TerminalId, base: u32) {
    let line = format!(
        // The shell works the marker out, so it never matches the typed line's echo, wherever
        // the prompt lands (Linux's sh prints it before the echo's output).
        "sleep {a} & nohup sleep {b} >/dev/null 2>&1 & (sleep {c} &); echo jobs-$((40+2))-started",
        a = base,
        b = base + 1,
        c = base + 2
    );
    machine.type_line(term, &line);
    machine.until_output(term, "jobs-42-started").await;
    for _ in 0..100 {
        if (base..base + 3).all(sleeping) {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the jobs didn't start");
}

#[tokio::test]
async fn end_kills_background_nohup_and_subshell_jobs() {
    let mut machine = sh();
    let term = machine.open(Folder::Home);
    leave_jobs(&mut machine, &term, 47101).await;
    machine.terminals.handle(Down::TermClose {
        term_id: term.clone(),
    });
    machine.until_exit(&term).await;
    assert!(all_gone(&[47101, 47102, 47103]).await, "a job outlived End");
}

#[tokio::test]
async fn stopping_the_machine_kills_every_session() {
    let mut machine = sh();
    let term = machine.open(Folder::Home);
    leave_jobs(&mut machine, &term, 47111).await;
    machine.terminals.end_all();
    assert!(
        all_gone(&[47111, 47112, 47113]).await,
        "a job outlived the machine"
    );
}

#[tokio::test]
async fn jobs_left_behind_go_when_the_shell_exits() {
    let mut machine = sh();
    let term = machine.open(Folder::Home);
    leave_jobs(&mut machine, &term, 47121).await;
    machine.type_line(&term, "exit 0");
    machine.until_exit(&term).await;
    assert!(
        all_gone(&[47121, 47122, 47123]).await,
        "a job outlived its shell"
    );
}

#[test]
fn a_runner_that_unwinds_takes_its_terminals_with_it() {
    let runtime = tokio::runtime::Runtime::new().unwrap();
    runtime.block_on(async {
        let mut machine = sh();
        let term = machine.open(Folder::Home);
        leave_jobs(&mut machine, &term, 47131).await;
        // The machine's own tasks still hold the terminal: only the runtime going (a panic,
        // a shutdown that never reaches end_all) drops it.
        drop(machine);
        assert!(sleeping(47131), "still running while the runtime lives");
    });
    drop(runtime);
    let gone = tokio::runtime::Runtime::new()
        .unwrap()
        .block_on(all_gone(&[47131, 47132, 47133]));
    assert!(gone, "a job outlived the runner");
}

#[tokio::test]
async fn the_folder_path_is_reported_once_open() {
    let mut machine = sh();
    let term = machine.open(Folder::Home);
    while !machine.opened.contains_key(&term) {
        machine.next().await;
    }
    let home = std::env::var("HOME").unwrap();
    assert_eq!(machine.opened[&term], home);
    machine.terminals.end_all();
}

#[tokio::test]
async fn a_clone_that_hangs_fails_the_open_and_counts_while_opening() {
    // A server that accepts and never answers: git waits on it for good.
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}/stuck.git", listener.local_addr().unwrap());
    let held = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let holder = std::sync::Arc::clone(&held);
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            holder.lock().unwrap().push(stream);
        }
    });

    let mut machine = Machine::with("/bin/sh".into(), Duration::from_millis(500));
    let term = machine.open(Folder::Project {
        id: ProjectId::generate(),
        repo: "stuck".into(),
        url,
        base: "HEAD".into(),
    });
    let marks = machine.terminals.marks();
    assert_eq!(marks.len(), 1, "an opening terminal is in hello");
    assert_eq!((marks[0].id.clone(), marks[0].cols), (term.clone(), 80));

    let exit = machine.until_exit(&term).await;
    assert_eq!(exit.reason, EndReason::Failed);
    assert!(exit.error.unwrap().contains("took longer"));
    assert!(machine.terminals.marks().is_empty());
    // Hang up on git, so it doesn't outlive the test.
    held.lock().unwrap().clear();
}

#[tokio::test]
async fn a_stopped_job_pauses_the_terminal_until_fg() {
    let mut machine = sh();
    let term = machine.open(Folder::Home);
    machine.type_line(&term, "echo ready-$((1+1))");
    machine.until_output(&term, "ready-2").await;
    machine.type_line(&term, "sleep 47141");
    for _ in 0..100 {
        if sleeping(47141) {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    // ⌃Z: the shell stops the job, says so and prints its prompt again.
    machine.terminals.handle(Down::TermSignal {
        term_id: term.clone(),
        signal: ainkrad_protocol::link::term::Signal::Tstp,
    });
    while machine.paused.get(&term) != Some(&true) {
        machine.next().await;
    }
    // `fg` resumes it in front: no longer paused.
    machine.type_line(&term, "fg");
    while machine.paused.get(&term) != Some(&false) {
        machine.next().await;
    }
    machine.terminals.handle(Down::TermClose {
        term_id: term.clone(),
    });
    machine.until_exit(&term).await;
    assert!(all_gone(&[47141]).await);
}
