use serde_json::json;

use super::*;

/// One fake secret of each shape. Shaped like the real thing, never valid.
const PLANTED: &[(&str, &str)] = &[
    (
        "anthropic_key",
        "sk-ant-oat01-Zx9QWERTYuiopASDFghjkl0123456789-_abcdEF",
    ),
    ("openai_key", "sk-proj-Q1w2E3r4T5y6U7i8O9p0AsDfGhJkLzXcVbNm"),
    ("openai_key", "sk-Q1w2E3r4T5y6U7i8O9p0AsDfGhJkLzXcVbNm"),
    (
        "github_token",
        "gho_Q1w2E3r4T5y6U7i8O9p0AsDfGhJkLzXcVbNm1234",
    ),
    (
        "github_token",
        "github_pat_11ABCDEFG0123456789_abcdefghijklmnop",
    ),
    (
        "github_token",
        "ghs_123456_eyJhbGciOiJSUzI1NiJ9.eyJpc3MiOiI0MjQyIn0.bm90LWEtcmVhbC1zaWduYXR1cmU",
    ),
    (
        "device_token",
        "ak_run_Zx9QWERTYuiopASDFghjkl0123456789-_abcdEFG",
    ),
    ("google_key", "AIzaSyD-9tSrke72PouQMnMX-a7eZSW0jkFMBWY"),
    ("aws_key", "AKIAIOSFODNN7EXAMPLE"),
    (
        "bearer",
        "Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl",
    ),
    (
        "private_key",
        "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----",
    ),
];

#[test]
fn every_shape_is_masked_with_its_kind() {
    let r = Redactor::new();
    for (kind, secret) in PLANTED {
        let out = r.text(&format!("before {secret} after")).into_owned();
        assert_eq!(
            out,
            format!("before [redacted:{kind}] after"),
            "shape {kind}"
        );
    }
}

#[test]
fn ordinary_text_is_left_alone() {
    let r = Redactor::new();
    for text in [
        "task-list and risk-assessment-document-for-the-whole-team",
        "sk-short",
        "ak_run_42",
        "the bearer of bad news",
        "xghp_Q1w2E3r4T5y6U7i8O9p0AsDfGhJkLzXcVbNm1234",
        "AKIAlower-case-is-not-a-key",
        "cargo test --package ainkrad-redact",
    ] {
        assert!(
            matches!(r.text(text), Cow::Borrowed(_)),
            "{text} was copied or changed"
        );
    }
}

#[test]
fn secret_keys_match_whole_words() {
    for key in [
        "GH_TOKEN",
        "apiKey",
        "x-api-key",
        "client-secret",
        "Authorization",
        "privateKey",
        "db.password",
    ] {
        assert!(is_secret_key(key), "{key} should be secret");
    }
    for key in [
        "tokenizer",
        "max_tokens",
        "key",
        "keyboard",
        "monkey",
        "title",
        "secretary",
    ] {
        assert!(!is_secret_key(key), "{key} should not be secret");
    }
}

#[test]
fn known_values_are_masked_longest_first() {
    let mut r = Redactor::new();
    r.known("short", "s3cr3t-value");
    r.known("long", "s3cr3t-value-with-more");
    r.known("tiny", "abc");
    assert_eq!(
        r.text("x s3cr3t-value-with-more y s3cr3t-value z abc"),
        "x [redacted:long] y [redacted:short] z abc"
    );
}

#[test]
fn json_masks_strings_keys_and_secret_named_fields() {
    let mut r = Redactor::new();
    r.known("github", "plain-looking-github-token");
    let mut value = json!({
        "title": "Reading README.md",
        "rawInput": { "command": "git push", "env": { "GH_TOKEN": "anything", "HOME": "/work" } },
        "apiKey": "whatever",
        "max_tokens": 4096,
        "lines": ["ok", "token is plain-looking-github-token"],
        "gho_Q1w2E3r4T5y6U7i8O9p0AsDfGhJkLzXcVbNm1234": true
    });
    r.json(&mut value);
    assert_eq!(
        value,
        json!({
            "title": "Reading README.md",
            "rawInput": { "command": "git push", "env": { "GH_TOKEN": "[redacted:GH_TOKEN]", "HOME": "/work" } },
            "apiKey": "[redacted:apiKey]",
            "max_tokens": 4096,
            "lines": ["ok", "token is [redacted:github]"],
            "[redacted:github_token]": true
        })
    );
}

#[test]
fn redacting_twice_changes_nothing() {
    let r = Redactor::new();
    let all = PLANTED
        .iter()
        .map(|(_, s)| *s)
        .collect::<Vec<_>>()
        .join(" ");
    let once = r.text(&all).into_owned();
    assert!(!once.contains("sk-") && !once.contains("BEGIN"), "{once}");
    assert_eq!(r.text(&once), once);
}

#[test]
fn debug_never_prints_values() {
    let mut r = Redactor::new();
    r.known("claude", "sk-ant-oat01-not-a-real-one-0123456789");
    let debug = format!("{r:?}");
    assert!(
        debug.contains("claude") && !debug.contains("sk-ant"),
        "{debug}"
    );
}
