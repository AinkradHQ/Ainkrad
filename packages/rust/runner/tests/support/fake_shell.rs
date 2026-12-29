//! A scripted shell for the terminal tests: run as `fake-shell -l`, it reads one command per
//! line from its terminal and answers in a shape the tests can wait for. The terminal echoes
//! what is typed, so every answer differs from its command:
//!
//! | command | prints |
//! |---|---|
//! | `say <text>` | `said:<text>` |
//! | `size` | `size:<cols>x<rows>` |
//! | `env <NAME>` | `env:<NAME>=<value>` or `env:<NAME> unset` |
//! | `pwd` | `pwd:<folder>` |
//! | `args` | `args:<its arguments, joined by spaces>` |
//! | `askpass <prompt>` | runs `$SSH_ASKPASS` with the prompt as typed (spaces kept); `askpass:[<answer>]` |
//! | `raw` | puts its terminal in raw mode, as ssh does once logged in; `raw` |
//! | `flood <n>` | `n` × `x`, then `flooded` |
//! | `title <text>` | sets the terminal's title (OSC 2) |
//! | `fail <text>` | `<text>`, then exits with 1 |
//! | `hang` | nothing; waits until signalled |
//! | `exit <code>` | nothing; exits with `code` |
//!
//! Each answer ends with the prompt `$ `.
#![allow(clippy::unwrap_used, clippy::expect_used, missing_docs)]

use std::io::{BufRead, Write};

fn main() {
    let mut out = std::io::stdout();
    write!(out, "$ ").unwrap();
    out.flush().unwrap();
    for line in std::io::stdin().lock().lines() {
        let Ok(line) = line else { return };
        if let Some(prompt) = line.strip_prefix("askpass ") {
            let helper = std::env::var("SSH_ASKPASS").unwrap();
            let answer = std::process::Command::new(helper)
                .arg(prompt)
                .output()
                .unwrap();
            let answer = String::from_utf8_lossy(&answer.stdout);
            writeln!(out, "askpass:[{}]", answer.trim_end_matches('\n')).unwrap();
            write!(out, "$ ").unwrap();
            out.flush().unwrap();
            continue;
        }
        let (command, arg) = line.trim().split_once(' ').unwrap_or((line.trim(), ""));
        match command {
            "say" => writeln!(out, "said:{arg}").unwrap(),
            "size" => {
                let size = rustix::termios::tcgetwinsize(std::io::stdin()).unwrap();
                writeln!(out, "size:{}x{}", size.ws_col, size.ws_row).unwrap();
            }
            "env" => match std::env::var(arg) {
                Ok(value) => writeln!(out, "env:{arg}={value}").unwrap(),
                Err(_) => writeln!(out, "env:{arg} unset").unwrap(),
            },
            "args" => {
                let args: Vec<String> = std::env::args().skip(1).collect();
                writeln!(out, "args:{}", args.join(" ")).unwrap();
            }
            "raw" => {
                let mut mode = rustix::termios::tcgetattr(std::io::stdin()).unwrap();
                mode.make_raw();
                rustix::termios::tcsetattr(
                    std::io::stdin(),
                    rustix::termios::OptionalActions::Now,
                    &mode,
                )
                .unwrap();
                writeln!(out, "raw").unwrap();
            }
            "pwd" => writeln!(out, "pwd:{}", std::env::current_dir().unwrap().display()).unwrap(),
            "flood" => {
                let n: usize = arg.parse().unwrap();
                out.write_all(&vec![b'x'; n]).unwrap();
                writeln!(out, "\nflooded").unwrap();
            }
            "title" => write!(out, "\x1b]2;{arg}\x07").unwrap(),
            "fail" => {
                writeln!(out, "{arg}").unwrap();
                out.flush().unwrap();
                std::process::exit(1);
            }
            "spin" => loop {
                std::hint::spin_loop();
            },
            "hang" => loop {
                std::thread::park();
            },
            "exit" => std::process::exit(arg.parse().unwrap_or(0)),
            _ => {}
        }
        write!(out, "$ ").unwrap();
        out.flush().unwrap();
    }
}
