//! The live progress line of `ainkrad core install` on a terminal: a bar, how far it is, the step
//! being done and how long it has taken, redrawn in place while the step runs.

use std::io::{IsTerminal, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

const WIDTH: usize = 24;
const SPIN: [char; 10] = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏'];

/// Runs `work` while the line shows step `done + 1` of at most `total`, then leaves the line as it is.
pub fn during<T>(done: usize, total: usize, label: &str, work: impl FnOnce() -> T) -> T {
    // Not a terminal (a log, `| tee`): no redraws, which flooded it with one frame per 100 ms. `end` still
    // writes the step's line once.
    if !std::io::stdout().is_terminal() {
        return work();
    }
    let stop = AtomicBool::new(false);
    std::thread::scope(|scope| {
        scope.spawn(|| {
            let start = Instant::now();
            let mut tick = 0;
            while !stop.load(Ordering::Relaxed) {
                let took = start.elapsed();
                let mark = SPIN[tick % SPIN.len()].to_string();
                draw(&line(&mark, done, total, label, Some(took)));
                tick += 1;
                std::thread::sleep(Duration::from_millis(100));
            }
        });
        let out = work();
        stop.store(true, Ordering::Relaxed);
        out
    })
}

/// The last word on the line: ✓ with what was done, or ✗ with the step that failed.
pub fn end(ok: bool, done: usize, total: usize, label: &str) {
    let mark = if ok {
        "\x1b[32m✓\x1b[0m"
    } else {
        "\x1b[31m✗\x1b[0m"
    };
    draw(&line(mark, done, total, label, None));
    println!();
}

/// `⠹ ━━━━━━━━━━━━━━━━━━━━━━━━  38%  Installing postgresql and caddy · 1m12s`, cut to the terminal.
fn line(mark: &str, done: usize, total: usize, label: &str, took: Option<Duration>) -> String {
    let total = total.max(1);
    let filled = (done.min(total) * WIDTH) / total;
    let percent = done.min(total) * 100 / total;
    let took = took
        .filter(|t| t.as_secs() >= 2)
        .map(|t| match t.as_secs() {
            s if s < 60 => format!(" · {s}s"),
            s => format!(" · {}m{:02}s", s / 60, s % 60),
        })
        .unwrap_or_default();
    let room = columns().saturating_sub(WIDTH + 12 + took.chars().count());
    let label: String = label.chars().take(room).collect();
    format!(
        "  {mark} \x1b[36m{}\x1b[2m{}\x1b[0m {percent:>3}%  {label}\x1b[2m{took}\x1b[0m",
        "━".repeat(filled),
        "━".repeat(WIDTH - filled),
    )
}

fn draw(line: &str) {
    let mut out = std::io::stdout().lock();
    if !out.is_terminal() {
        let _ = write!(out, "{}", strip(line));
        return;
    }
    let _ = write!(out, "\r\x1b[K{line}");
    let _ = out.flush();
}

/// The line without its colours, for a log.
fn strip(line: &str) -> String {
    let mut out = String::new();
    let mut chars = line.chars();
    while let Some(c) = chars.next() {
        if c == '\x1b' {
            chars.by_ref().find(|c| c.is_ascii_alphabetic());
        } else {
            out.push(c);
        }
    }
    out
}

fn columns() -> usize {
    // A terminal that doesn't say its width (0) gets 80.
    match rustix::termios::tcgetwinsize(std::io::stdout()).map(|size| size.ws_col) {
        Ok(0) | Err(_) => 80,
        Ok(cols) => usize::from(cols).max(60),
    }
}

/// A step's words for the line: its first clause, starting with a capital.
pub fn label(what: &str) -> String {
    let short = what.split(" (").next().unwrap_or(what);
    let mut chars = short.chars();
    chars.next().map_or_else(String::new, |first| {
        first.to_uppercase().chain(chars).collect()
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_label_is_the_first_clause_with_a_capital() {
        assert_eq!(
            label("install postgresql and caddy with apt (this can take minutes)"),
            "Install postgresql and caddy with apt"
        );
        assert_eq!(label("start Core"), "Start Core");
    }

    #[test]
    fn a_log_gets_the_line_without_colours() {
        assert_eq!(
            strip("  \x1b[32m✓\x1b[0m \x1b[36m━\x1b[2m━\x1b[0m done"),
            "  ✓ ━━ done"
        );
    }

    #[test]
    fn the_bar_fills_with_the_steps_done() {
        let half = line("x", 6, 12, "Step", None);
        assert!(half.contains(&format!("{}\x1b[2m{}", "━".repeat(12), "━".repeat(12))));
        assert!(half.contains(" 50%"));
        assert!(
            line("x", 20, 12, "Step", None).contains("100%"),
            "more steps than planned stays at 100%"
        );
        assert!(line("x", 1, 12, "Step", Some(Duration::from_secs(72))).contains("1m12s"));
    }
}
