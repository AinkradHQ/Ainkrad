//! Removes secrets from text and JSON before anything is stored, sent or shown. Machines redact
//! every session update before it leaves the box, and Core redacts again before it stores it.
//!
//! Three passes, each replacing the secret with `[redacted:<kind>]`:
//!
//! 1. **Known values**: the secrets this process holds (a session's agent login, the GitHub
//!    token, its own device token), registered with [`Redactor::known`].
//! 2. **Key shapes**: tokens recognisable by their prefix, such as `sk-ant-…`, `ghp_…`,
//!    `ak_run_…`, `Bearer …` and PEM private keys.
//! 3. **Secret-named fields** (JSON only): a string under a key like `token`, `api_key` or
//!    `password`.
//!
//! ponytail: each string is redacted on its own. A secret split across two streamed chunks gets
//! through; join a message's chunks before redacting if that ever shows up. Shapes are prefix
//! based, so a secret with no known prefix and no registered value gets through too.

use std::sync::LazyLock;

use regex::Regex;
use serde_json::Value;

/// Known values shorter than this are ignored: masking them would mangle ordinary text.
const MIN_KNOWN_LEN: usize = 8;

/// `(kind, pattern)`. Each starts at a word boundary, so `xghp_…` inside a word is left alone.
const SHAPES: &[(&str, &str)] = &[
    (
        "private_key",
        r"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----",
    ),
    ("anthropic_key", r"\bsk-ant-[A-Za-z0-9_-]{20,}"),
    ("openai_key", r"\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}"),
    (
        "github_token",
        r"\b(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,})",
    ),
    ("device_token", r"\bak_(?:app|run)_[A-Za-z0-9_-]{32,}"),
    ("google_key", r"\bAIza[A-Za-z0-9_-]{30,}"),
    ("aws_key", r"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"),
    ("bearer", r"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]{8,}"),
];

static PATTERNS: LazyLock<Vec<(&str, Regex)>> = LazyLock::new(|| {
    SHAPES
        .iter()
        .map(|(kind, pattern)| (*kind, Regex::new(pattern).expect("valid pattern")))
        .collect()
});

/// Words that mark a JSON key as holding a secret, matched in the key with `_`, `-` and `.`
/// removed and lowercased: `GH_TOKEN`, `apiKey`, `client-secret`.
const SECRET_KEY_WORDS: &[&str] = &[
    "token",
    "secret",
    "password",
    "passwd",
    "credential",
    "authorization",
    "apikey",
    "privatekey",
    "accesskey",
];

#[derive(Default, Clone)]
pub struct Redactor {
    /// `(kind, value)`, longest value first so a value containing another is masked whole.
    known: Vec<(String, String)>,
}

impl std::fmt::Debug for Redactor {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Redactor")
            .field(
                "known",
                &self.known.iter().map(|(kind, _)| kind).collect::<Vec<_>>(),
            )
            .finish()
    }
}

impl Redactor {
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Masks `value` wherever it appears, as `[redacted:<kind>]`. Values shorter than 8 bytes
    /// are ignored.
    pub fn known(&mut self, kind: &str, value: &str) {
        if value.len() < MIN_KNOWN_LEN || self.known.iter().any(|(_, v)| v == value) {
            return;
        }
        self.known.push((kind.to_owned(), value.to_owned()));
        self.known.sort_by_key(|(_, v)| std::cmp::Reverse(v.len()));
    }

    /// `text` with every known value and key shape masked.
    #[must_use]
    pub fn text(&self, text: &str) -> String {
        let mut out = text.to_owned();
        for (kind, value) in &self.known {
            if out.contains(value.as_str()) {
                out = out.replace(value.as_str(), &format!("[redacted:{kind}]"));
            }
        }
        for (kind, pattern) in PATTERNS.iter() {
            if pattern.is_match(&out) {
                out = pattern
                    .replace_all(&out, format!("[redacted:{kind}]"))
                    .into_owned();
            }
        }
        out
    }

    /// Redacts every string in `value` in place, keys included, and replaces any string under a
    /// secret-named key.
    pub fn json(&self, value: &mut Value) {
        match value {
            Value::String(s) => *s = self.text(s),
            Value::Array(items) => items.iter_mut().for_each(|item| self.json(item)),
            Value::Object(map) => {
                let fields = std::mem::take(map);
                for (key, mut field) in fields {
                    if field.is_string() && is_secret_key(&key) {
                        field = Value::String(format!("[redacted:{key}]"));
                    } else {
                        self.json(&mut field);
                    }
                    map.insert(self.text(&key), field);
                }
            }
            Value::Null | Value::Bool(_) | Value::Number(_) => {}
        }
    }
}

fn is_secret_key(key: &str) -> bool {
    let key: String = key
        .chars()
        .filter(|c| !matches!(c, '_' | '-' | '.'))
        .flat_map(char::to_lowercase)
        .collect();
    SECRET_KEY_WORDS.iter().any(|word| key.contains(word))
}

#[cfg(test)]
mod tests;
