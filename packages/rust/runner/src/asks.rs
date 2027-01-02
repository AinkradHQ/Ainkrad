//! Agents that ask before they act. One with modes asks through the session's mode. One without
//! asks through a setting of its own, which the machine turns on: OpenCode allows every tool
//! unless told otherwise, so a session ran any command and left its folder with no card
//! (2027-01-01 walk). One started to skip its asks is said to, so the app can label it Bypass.

use std::collections::BTreeMap;
use std::path::Path;
use std::process::Command;
use std::time::Duration;

use crate::output::output_within;

/// The variable OpenCode reads inline config from.
const OPENCODE_CONFIG: &str = "OPENCODE_CONFIG_CONTENT";
/// Arguments that start an agent without its asks.
const SKIPS: [&str; 3] = [
    "--dangerously-skip-permissions",
    "--dangerously-bypass-approvals-and-sandbox",
    "--yolo",
];
/// `opencode --version` answers within a second or so; one still running after this has hung, and
/// the session waits behind it.
const VERSION_LIMIT: Duration = Duration::from_secs(5);

fn program(command: &[String]) -> &str {
    let first = command.first().map_or("", String::as_str);
    Path::new(first)
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or(first)
}

fn major(version: &str) -> Option<u32> {
    let first = version.trim().trim_start_matches('v').split('.').next();
    first.and_then(|n| n.parse().ok())
}

/// What `program --version` prints, when a version can be read in it. Blocking.
fn read_version(program: &str) -> Option<String> {
    let mut command = Command::new(program);
    command.arg("--version").env("PATH", crate::tools::path());
    let out = output_within(command, VERSION_LIMIT)?;
    Some(String::from_utf8_lossy(&out).into_owned()).filter(|version| major(version).is_some())
}

/// OpenCode's config that makes it ask before edits, commands, the web and paths outside its
/// folder. `version` is what `opencode --version` prints: 2 and later read `permissions` (rules,
/// after its base policy that allows all), earlier ones `permission` (a map).
fn opencode_config(version: &str) -> &'static str {
    if major(version).unwrap_or(1) >= 2 {
        r#"{"permissions":[{"action":"edit","resource":"*","effect":"ask"},{"action":"shell","resource":"*","effect":"ask"},{"action":"webfetch","resource":"*","effect":"ask"},{"action":"websearch","resource":"*","effect":"ask"},{"action":"external_directory","resource":"*","effect":"ask"}]}"#
    } else {
        r#"{"permission":{"edit":"ask","bash":"ask","webfetch":"ask","external_directory":"ask"}}"#
    }
}

/// Turns on the asks of the agent `command` starts, in the variables its session runs with. What
/// a machine's `config.toml` set there stays. Blocking: it asks OpenCode for its version.
pub fn turn_on(command: &[String], env: &mut BTreeMap<String, String>) {
    if program(command) != "opencode" || env.contains_key(OPENCODE_CONFIG) {
        return;
    }
    let version = read_version(&command[0]).unwrap_or_default();
    env.insert(
        OPENCODE_CONFIG.to_owned(),
        opencode_config(&version).to_owned(),
    );
}

/// Whether the agent asks before it acts, when the machine can tell: `modes` says it offers
/// modes, `env` is what its `config.toml` sets. Blocking: it asks OpenCode for its version.
pub fn asks(command: &[String], modes: bool, env: &BTreeMap<String, String>) -> Option<bool> {
    if command.iter().any(|arg| SKIPS.contains(&arg.as_str())) {
        return Some(false);
    }
    match program(command) {
        _ if modes => Some(true),
        // Its owner wrote its config: what that allows isn't read here.
        // Without its version the config it reads is a guess, so it isn't said to ask.
        "opencode" => {
            (!env.contains_key(OPENCODE_CONFIG)).then(|| read_version(&command[0]).is_some())
        }
        // Antigravity asks unless started with its skip flag.
        "agy" => Some(true),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    fn command(words: &[&str]) -> Vec<String> {
        words.iter().map(|word| (*word).to_owned()).collect()
    }

    #[test]
    fn opencode_is_told_to_ask_in_the_form_its_version_reads() {
        assert!(opencode_config("v2.2.3\n").starts_with(r#"{"permissions":[{"action":"edit""#));
        for old in ["1.19.6", "0.15.0", "", "not a version"] {
            assert!(
                opencode_config(old).starts_with(r#"{"permission":{"edit":"ask""#),
                "{old}"
            );
        }
        // Both are JSON.
        for version in ["2.0.0", "1.0.0"] {
            assert!(serde_json::from_str::<serde_json::Value>(opencode_config(version)).is_ok());
        }
    }

    #[test]
    fn each_agent_says_whether_it_asks() {
        let none = BTreeMap::new();
        let own: BTreeMap<String, String> = [(OPENCODE_CONFIG.to_owned(), "{}".to_owned())].into();
        assert_eq!(
            asks(&command(&["npx", "-y", "claude-agent-acp"]), true, &none),
            Some(true)
        );
        let dir = tempfile::tempdir().unwrap();
        let opencode = dir.path().join("opencode");
        std::fs::write(&opencode, "#!/bin/sh\necho 1.19.6\n").unwrap();
        std::fs::set_permissions(&opencode, std::fs::Permissions::from_mode(0o755)).unwrap();
        let installed = command(&[opencode.to_str().unwrap(), "acp"]);
        assert_eq!(asks(&installed, false, &none), Some(true));
        // Its version can't be read.
        let gone = command(&["/nowhere/opencode", "acp"]);
        assert_eq!(asks(&gone, false, &none), Some(false));
        assert_eq!(asks(&command(&["opencode", "acp"]), false, &own), None);
        assert_eq!(asks(&command(&["agy", "acp"]), false, &none), Some(true));
        let skips = command(&["agy", "acp", "--dangerously-skip-permissions"]);
        assert_eq!(asks(&skips, true, &none), Some(false));
        assert_eq!(asks(&command(&["my-agent"]), false, &none), None);

        // Only OpenCode gets a variable, and a machine's own stays.
        let mut env = BTreeMap::new();
        turn_on(&command(&["agy", "acp"]), &mut env);
        assert!(env.is_empty());
        let mut kept = own.clone();
        turn_on(&command(&["opencode", "acp"]), &mut kept);
        assert_eq!(kept, own);
    }
}
