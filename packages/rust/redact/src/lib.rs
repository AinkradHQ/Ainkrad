//! Removes secrets from text and JSON before anything is stored, sent or shown. Machines redact
//! every session update before it leaves the box, and Core redacts again before it stores it.
//!
//! Three passes, each replacing the secret with `[redacted:<kind>]`:
//!
//! 1. **Known values**: the secrets this process holds (a session's agent login, the GitHub
//!    token, its own device token), registered with [`Redactor::known`]. One pass for all of
//!    them.
//! 2. **Key shapes**: tokens recognisable by their prefix, such as `sk-ant-…`, `ghp_…`,
//!    `ak_run_…`, `Bearer …` and PEM private keys. One combined pattern, one pass.
//! 3. **Secret-named fields** (JSON only): a string under a key whose words include `token`,
//!    `secret`, `password` and the like, or end in `key` after another word (`api_key`).
//!
//! Text with nothing to mask is returned borrowed, without a copy.
//!
//! ponytail: each string is redacted on its own. A secret split across two streamed chunks gets
//! through; join a message's chunks before redacting if that ever shows up. Shapes are prefix
//! based, so a secret with no known prefix and no registered value gets through too.
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

use std::borrow::Cow;
use std::sync::LazyLock;

use aho_corasick::{AhoCorasick, MatchKind};
use regex::{Captures, Regex};
use serde_json::Value;

/// Known values shorter than this are ignored: masking them would mangle ordinary text.
const MIN_KNOWN_LEN: usize = 8;

/// `(kind, pattern)`. Earlier entries win where two match at the same place, so longer prefixes
/// come before the shorter ones they extend. Patterns must not hold capture groups: each one's
/// position here is its group number in [`SHAPES`].
const SHAPE_LIST: &[(&str, &str)] = &[
    (
        "private_key",
        r"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----",
    ),
    ("anthropic_key", r"\bsk-ant-[A-Za-z0-9_-]{20,}"),
    ("openai_key", r"\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}"),
    (
        "github_token",
        // A GitHub App's installation token is `ghs_` and a JWT, dots and all, so it goes first.
        r"\b(?:ghs_[A-Za-z0-9._-]{36,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,})",
    ),
    ("device_token", r"\bak_(?:app|run)_[A-Za-z0-9_-]{32,}"),
    ("google_key", r"\bAIza[A-Za-z0-9_-]{30,}"),
    ("aws_key", r"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"),
    ("bearer", r"\b(?i:bearer)\s+[A-Za-z0-9._~+/=-]{8,}"),
];

/// Every shape as one alternation, `(shape0)|(shape1)|…`.
#[allow(
    clippy::expect_used,
    reason = "the patterns are constants; every_shape_is_masked_with_its_kind compiles them"
)]
static SHAPES: LazyLock<Regex> = LazyLock::new(|| {
    let alternation = SHAPE_LIST
        .iter()
        .map(|(_, pattern)| format!("({pattern})"))
        .collect::<Vec<_>>()
        .join("|");
    Regex::new(&alternation).expect("valid shape patterns")
});

/// Words that mark a JSON key as holding a secret.
const SECRET_WORDS: &[&str] = &[
    "token",
    "secret",
    "password",
    "passwd",
    "credential",
    "credentials",
    "authorization",
    "apikey",
    "privatekey",
];

/// Masks secrets. Cheap to clone; build one per session or process and register what it holds.
#[derive(Default, Clone)]
pub struct Redactor {
    /// `(kind, value)` of every registered secret.
    known: Vec<(String, String)>,
    /// Finds all known values in one pass; `None` until one is registered.
    matcher: Option<AhoCorasick>,
    /// `[redacted:<kind>]` for each entry of `known`, in the same order.
    replacements: Vec<String>,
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
    /// A redactor that knows no values yet; key shapes are always masked.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Masks `value` wherever it appears, as `[redacted:<kind>]`. Values shorter than 8 bytes,
    /// and values already registered, are ignored.
    pub fn known(&mut self, kind: &str, value: &str) {
        if value.len() < MIN_KNOWN_LEN || self.known.iter().any(|(_, v)| v == value) {
            return;
        }
        self.known.push((kind.to_owned(), value.to_owned()));
        self.replacements.push(format!("[redacted:{kind}]"));
        self.matcher = Some(build_matcher(&self.known));
    }

    /// `text` with every known value and key shape masked; borrowed when nothing matched.
    #[must_use]
    pub fn text<'a>(&self, text: &'a str) -> Cow<'a, str> {
        let text = match &self.matcher {
            Some(matcher) if matcher.is_match(text) => {
                Cow::Owned(matcher.replace_all(text, &self.replacements))
            }
            _ => Cow::Borrowed(text),
        };
        if !SHAPES.is_match(&text) {
            return text;
        }
        Cow::Owned(
            SHAPES
                .replace_all(&text, |caps: &Captures<'_>| {
                    format!("[redacted:{}]", shape_kind(caps))
                })
                .into_owned(),
        )
    }

    /// Redacts every string in `value` in place, keys included, and replaces any string under a
    /// secret-named key.
    pub fn json(&self, value: &mut Value) {
        match value {
            Value::String(s) => {
                if let Cow::Owned(masked) = self.text(s) {
                    *s = masked;
                }
            }
            Value::Array(items) => items.iter_mut().for_each(|item| self.json(item)),
            Value::Object(map) => {
                for (key, mut field) in std::mem::take(map) {
                    if field.is_string() && is_secret_key(&key) {
                        field = Value::String(format!("[redacted:{key}]"));
                    } else {
                        self.json(&mut field);
                    }
                    map.insert(self.text(&key).into_owned(), field);
                }
            }
            Value::Null | Value::Bool(_) | Value::Number(_) => {}
        }
    }
}

#[allow(
    clippy::expect_used,
    reason = "building only fails past aho-corasick's size limits, far beyond a few secrets"
)]
fn build_matcher(known: &[(String, String)]) -> AhoCorasick {
    AhoCorasick::builder()
        .match_kind(MatchKind::LeftmostLongest)
        .build(known.iter().map(|(_, value)| value))
        .expect("a handful of secrets fits")
}

/// The kind of the shape that matched: its group number is its position in [`SHAPE_LIST`].
fn shape_kind(caps: &Captures<'_>) -> &'static str {
    SHAPE_LIST
        .iter()
        .enumerate()
        .find(|(i, _)| caps.get(i + 1).is_some())
        .map_or("secret", |(_, (kind, _))| kind)
}

/// Whether `key` names a secret: `GH_TOKEN`, `apiKey`, `client-secret`, but not `tokenizer`,
/// `max_tokens` or a bare `key`.
fn is_secret_key(key: &str) -> bool {
    let words = words(key);
    words
        .iter()
        .enumerate()
        .any(|(i, word)| SECRET_WORDS.contains(&word.as_str()) || (word == "key" && i > 0))
}

/// `key` split at non-alphanumerics and lower-to-upper case changes, lowercased.
fn words(key: &str) -> Vec<String> {
    let mut words = Vec::new();
    let mut word = String::new();
    let mut after_lower = false;
    for c in key.chars() {
        if !c.is_alphanumeric() || (c.is_uppercase() && after_lower) {
            if !word.is_empty() {
                words.push(std::mem::take(&mut word));
            }
            after_lower = false;
            if !c.is_alphanumeric() {
                continue;
            }
        }
        word.extend(c.to_lowercase());
        after_lower = c.is_lowercase() || c.is_ascii_digit();
    }
    if !word.is_empty() {
        words.push(word);
    }
    words
}

#[cfg(test)]
mod tests;
