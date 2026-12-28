//! Terminal output as plain text: what a terminal shows, without what it only draws. Used by the
//! login on a pseudo-terminal (to spot its prompts) and by terminals (their last line). Also
//! bytes as hex, for tokens and digests.

use std::sync::LazyLock;

use regex::Regex;

/// What a terminal draws but doesn't show as text: CSI (colours, cursor moves), OSC (titles,
/// links), DCS/SOS/PM/APC strings, every other escape (keypad `ESC =`, charsets `ESC ( B`), and
/// control characters other than newline and tab.
#[allow(
    clippy::expect_used,
    reason = "a constant pattern; this module's tests compile it"
)]
static ESCAPES: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
        r"\x1b\[[0-?]*[ -/]*[@-~]",
        r"|\x1b\][^\x07\x1b]*(\x07|\x1b\\)?",
        r"|\x1b[PX^_][^\x1b]*(\x1b\\)?",
        r"|\x1b[ -/]*[0-~]",
        r"|[\x00-\x08\x0b-\x1a\x1c-\x1f\x7f]",
    ))
    .expect("a valid pattern")
});

/// What a terminal shows of `text`.
pub(crate) fn plain(text: &str) -> String {
    ESCAPES.replace_all(text, "").into_owned()
}

/// `bytes` as lowercase hex.
pub(crate) fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::plain;

    #[test]
    fn escapes_and_controls_strip_to_what_shows() {
        assert_eq!(plain("Paste \x1b[1mcode\x1b[0m:"), "Paste code:");
        assert_eq!(
            plain("link \x1b]8;;https://x\x07text\x1b]8;;\x07"),
            "link text"
        );
        // Keypad mode, charsets, a DCS string and stray controls (a powerlevel10k prompt).
        assert_eq!(plain("╰─ ─╯\x1b="), "╰─ ─╯");
        assert_eq!(plain("\x1b(Bok\x1b)0\x0f\x07"), "ok");
        assert_eq!(plain("a\x1bP1$r0m\x1b\\b\r\n\tc"), "ab\n\tc");
    }
}
