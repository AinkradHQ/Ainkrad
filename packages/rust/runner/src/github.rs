//! GitHub access for sessions (E3-12). When a `session.start` carries Core's GitHub token, it is
//! written to `<state>/logins/github/token` (0600). The machine's own git calls and the agent then
//! run with a git config that clears any machine-wide helper for github.com and asks
//! `ainkrad git-credential` instead, which answers with the token for github.com only. The agent
//! also gets `GH_TOKEN` for `gh`. Without a GitHub login nothing is set, and git uses the
//! machine's own setup.

use std::collections::BTreeMap;
use std::fs;
use std::io::{BufRead, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use ainkrad_protocol::link::GitHub;

const HELPER_KEY: &str = "credential.https://github.com.helper";

fn token_file(state: &Path) -> PathBuf {
    state.join("logins").join("github").join("token")
}

/// Writes the token a start carries, or removes it when the start carries none (Core logged
/// out). A resumed session has no start, so it keeps what is there.
pub(crate) fn apply(state: &Path, github: Option<&GitHub>, resumed: bool) -> std::io::Result<()> {
    let file = token_file(state);
    match github {
        Some(github) => {
            let folder = file.parent().unwrap_or(state);
            fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(folder)?;
            // Replaced, not rewritten in place, so a git asking at this moment reads a whole token.
            let fresh = file.with_extension("new");
            fs::OpenOptions::new()
                .write(true)
                .create(true)
                .truncate(true)
                .mode(0o600)
                .open(&fresh)?
                .write_all(github.token.as_bytes())?;
            fs::rename(fresh, &file)
        }
        None if resumed => Ok(()),
        None => match fs::remove_file(&file) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        },
    }
}

/// The variables that hand github.com the token, through `ainkrad` at `exe`; empty without one.
pub fn env(state: &Path, exe: &Path) -> BTreeMap<String, String> {
    let file = token_file(state);
    let Ok(token) = fs::read_to_string(&file) else {
        return BTreeMap::new();
    };
    let helper = format!("!{} git-credential {}", quote(exe), quote(&file));
    BTreeMap::from([
        ("GH_TOKEN".into(), token),
        ("GIT_CONFIG_COUNT".into(), "2".into()),
        ("GIT_CONFIG_KEY_0".into(), HELPER_KEY.into()),
        // Empty: forgets any helper the machine has for github.com, such as the keychain.
        ("GIT_CONFIG_VALUE_0".into(), String::new()),
        ("GIT_CONFIG_KEY_1".into(), HELPER_KEY.into()),
        ("GIT_CONFIG_VALUE_1".into(), helper),
    ])
}

/// For git's shell: one argument, whatever the path holds.
fn quote(path: &Path) -> String {
    format!("'{}'", path.to_string_lossy().replace('\'', r"'\''"))
}

/// `ainkrad git-credential <token file> <action>`: git's credential helper protocol. For `get`
/// on `https://github.com` it answers with the token; for any other host, or `store`/`erase`, it
/// says nothing, so git goes on as if it weren't there.
pub fn credential(
    token_file: &Path,
    action: &str,
    input: impl BufRead,
    mut out: impl Write,
) -> std::io::Result<()> {
    if action != "get" {
        return Ok(());
    }
    let asked: BTreeMap<String, String> = input
        .lines()
        .map_while(Result::ok)
        .take_while(|line| !line.is_empty())
        .filter_map(|line| {
            line.split_once('=')
                .map(|(k, v)| (k.to_owned(), v.to_owned()))
        })
        .collect();
    let github = asked.get("protocol").map(String::as_str) == Some("https")
        && asked.get("host").map(String::as_str) == Some("github.com");
    if !github {
        return Ok(());
    }
    let Ok(token) = fs::read_to_string(token_file) else {
        return Ok(());
    };
    writeln!(out, "username=x-access-token\npassword={}", token.trim())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(file: &Path, action: &str, input: &str) -> String {
        let mut out = Vec::new();
        credential(file, action, input.as_bytes(), &mut out).unwrap();
        String::from_utf8(out).unwrap()
    }

    #[test]
    fn the_helper_answers_for_github_only() {
        let root = tempfile::tempdir().unwrap();
        apply(
            root.path(),
            Some(&GitHub {
                token: "gho_secret".into(),
            }),
            false,
        )
        .unwrap();
        let file = token_file(root.path());
        let mode = fs::metadata(&file).unwrap().permissions();
        assert_eq!(
            std::os::unix::fs::PermissionsExt::mode(&mode) & 0o777,
            0o600
        );

        let github = "protocol=https\nhost=github.com\npath=example/demo.git\n\n";
        assert_eq!(
            ask(&file, "get", github),
            "username=x-access-token\npassword=gho_secret\n"
        );
        assert_eq!(ask(&file, "get", "protocol=https\nhost=gitlab.com\n"), "");
        assert_eq!(ask(&file, "get", "protocol=http\nhost=github.com\n"), "");
        assert_eq!(ask(&file, "store", github), "");

        // A resumed session keeps it; a start without GitHub removes it.
        apply(root.path(), None, true).unwrap();
        assert!(file.exists());
        apply(root.path(), None, false).unwrap();
        assert!(!file.exists() && env(root.path(), Path::new("/x")).is_empty());
        assert_eq!(ask(&file, "get", github), "");
    }
}
