//! The keyboard: keys one at a time while following, and secrets read without echo.

use std::io::{BufRead, IsTerminal};

use ainkrad_runner::{Error, Result};

/// Keys arrive one at a time, unechoed, while it lives; the terminal is restored on drop.
pub struct RawKeys(bool);

impl RawKeys {
    pub fn new() -> Self {
        Self(std::io::stdin().is_terminal() && stty(&["-icanon", "-echo", "min", "1"]))
    }
}

impl Drop for RawKeys {
    fn drop(&mut self) {
        if self.0 {
            stty(&["icanon", "echo"]);
        }
    }
}

fn stty(args: &[&str]) -> bool {
    std::process::Command::new("stty")
        .args(args)
        .stdin(std::process::Stdio::inherit())
        .status()
        .is_ok_and(|s| s.success())
}

/// A line from stdin, unechoed on a terminal. Never from argv, where `ps` would show it.
pub fn read_secret(prompt: &str) -> Result<String> {
    let tty = std::io::stdin().is_terminal();
    if tty {
        eprint!("{prompt}");
        stty(&["-echo"]);
    }
    let mut line = String::new();
    let read = std::io::stdin().lock().read_line(&mut line);
    if tty {
        stty(&["echo"]);
        eprintln!();
    }
    read.map_err(|e| Error::Login(e.to_string()))?;
    let value = line.trim().to_owned();
    if value.is_empty() {
        return Err(Error::Login("No key was given.".into()));
    }
    Ok(value)
}
