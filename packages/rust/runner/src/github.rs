//! GitHub access (E3-12), always Core's. Each job that reaches GitHub (an AI Session, a push, a
//! terminal, Core's daily clean) gets Core's tokens in its frame, written to its own folder
//! `<state>/github/<job>/` (0700, files 0600) and removed with it: the machine keeps no GitHub
//! login of its own. git then runs with a config that clears any machine-wide
//! helper for github.com and asks `ainkrad git-credential` instead, which answers with the token
//! for github.com only, the token for the repo's owner when Core sent one per owner (`owners`,
//! one `owner token` per line); `gh` gets a config folder of its own and runs through `bin/gh`,
//! which hands it the token of the repo's owner (`-R owner/repo`, else the folder's origin), else
//! the job's. The token is in no job's environment: there every program the job starts (a
//! package's install script, a test) would inherit it, and `env` would print it. Only a terminal,
//! the person's own shell, has `GH_TOKEN`. Without a token github.com gets nothing, never the
//! machine's own login.
//!
//! ponytail: the files are still the job's to read (0600, outside its worktree, so a read asks
//! in a mode that asks): `gh` and git run as the same user. Out of reach for good means a
//! sandbox, or short-lived tokens scoped to the job's repos (a GitHub App's).

use std::collections::BTreeMap;
use std::fs;
use std::io::{BufRead, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use ainkrad_protocol::link::GitHub;

const HELPER_KEY: &str = "credential.https://github.com.helper";
/// git gives the helper the repo's path (`owner/repo.git`), so it can pick the owner's token.
const PATH_KEY: &str = "credential.https://github.com.useHttpPath";

fn token_file(folder: &Path) -> PathBuf {
    folder.join("token")
}

/// Beside the token: `owner token` per line, for repos of other owners.
fn owners_file(token_file: &Path) -> PathBuf {
    token_file.with_file_name("owners")
}

/// Beside the token: the account's name and email, one per line, which the job commits as.
fn identity_file(token_file: &Path) -> PathBuf {
    token_file.with_file_name("identity")
}

/// Writes `content` to `file` with `mode` whole: replaced, not rewritten in place, so a git or a
/// shell reading it at this moment reads all of it.
pub(crate) fn write_whole(file: &Path, content: &str, mode: u32) -> std::io::Result<()> {
    let fresh = file.with_extension("new");
    // A leftover would keep its own mode: `mode` applies only to a file being made.
    remove(&fresh)?;
    fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(mode)
        .open(&fresh)?
        .write_all(content.as_bytes())?;
    fs::rename(fresh, file)
}

/// `bin/gh`: picks the token of the owner `gh` works on, else the job's own, then runs the real
/// `gh` (the next one on `PATH`) with it. Tokens stay in the folder's files, never in the script.
fn shim(folder: &Path) -> String {
    let folder = quote(folder);
    format!(
        r#"#!/bin/sh
# Ainkrad: gh with Core's token for the repo's owner.
dir={folder}
repo= prev=
for a in "$@"; do
  case "$prev" in -R|--repo) repo=$a ;; esac
  case "$a" in --repo=*) repo=${{a#--repo=}} ;; -R?*) repo=${{a#-R}} ;; esac
  prev=$a
done
[ -n "$repo" ] || repo=$(git remote get-url origin 2>/dev/null)
owner=$(printf '%s' "$repo" | sed -E 's#^(https://|ssh://)?(git@)?github\.com[:/]##; s#/.*##' | tr 'A-Z' 'a-z')
token=$(awk -v o="$owner" '$1 == o {{ print $2 }}' "$dir/owners" 2>/dev/null)
[ -n "$token" ] || token=$(cat "$dir/token" 2>/dev/null)
[ -n "$token" ] && GH_TOKEN=$token && export GH_TOKEN
set -f; IFS=:; path=
for d in $PATH; do [ "$d" = "$dir/bin" ] || path=${{path:+$path:}}$d; done
unset IFS; PATH=$path
command -v gh >/dev/null 2>&1 || {{
  echo "gh isn't installed on this machine, so nothing here can reach GitHub's pull requests or CI." >&2
  echo "Install it there (macOS: brew install gh; Debian or Ubuntu: sudo apt install gh), then try again." >&2
  exit 127
}}
exec gh "$@"
"#
    )
}

fn remove(file: &Path) -> std::io::Result<()> {
    match fs::remove_file(file) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    }
}

/// A job's own GitHub folder: `github/<job>`, the job a session's or a terminal's id, `clean`, or
/// a push's `push-<req>`.
pub(crate) fn folder(state: &Path, job: &str) -> PathBuf {
    state.join("github").join(job)
}

/// A job's GitHub folder, removed when the job is done (this is dropped).
pub(crate) struct Held(pub(crate) PathBuf);

/// Writes the tokens of a job that lasts as long as the returned [`Held`].
pub(crate) fn hold(state: &Path, job: &str, github: Option<&GitHub>) -> std::io::Result<Held> {
    let held = Held(folder(state, job));
    apply(&held.0, github, false)?;
    Ok(held)
}

impl Drop for Held {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Removes a job's GitHub folder, once it is done.
pub(crate) fn forget(state: &Path, job: &str) {
    match fs::remove_dir_all(folder(state, job)) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
            tracing::warn!(job, error = %e, "couldn't remove a GitHub login");
        }
        _ => {}
    }
}

/// Removes the GitHub folders of jobs the machine no longer runs (all but `keep`), as a crash or
/// a restart leaves them: no terminal, push or clean outlives the machine process.
pub(crate) fn forget_all_but(state: &Path, keep: &[&str]) {
    for entry in fs::read_dir(state.join("github"))
        .into_iter()
        .flatten()
        .flatten()
    {
        let name = entry.file_name();
        let job = name.to_string_lossy();
        if !keep.contains(&job.as_ref()) {
            forget(state, &job);
        }
    }
}

/// The job's own token, for a terminal's `GH_TOKEN`.
pub(crate) fn token(folder: &Path) -> Option<String> {
    fs::read_to_string(token_file(folder)).ok()
}

/// Every token in a job's folder, so its logs can hide them.
pub(crate) fn tokens(folder: &Path) -> Vec<String> {
    let file = token_file(folder);
    let owners = fs::read_to_string(owners_file(&file)).unwrap_or_default();
    (fs::read_to_string(&file).ok().into_iter())
        .chain(
            owners
                .lines()
                .filter_map(|line| line.split_once(' '))
                .map(|(_, t)| t.to_owned()),
        )
        .collect()
}

/// Writes the token a job's frame carries into its `folder`, or removes it when the frame
/// carries none (Core has no connection for the owner). A resumed session has no start, so it
/// keeps what is there, with this version's `bin/gh`: one written by an older machine counted on
/// `GH_TOKEN` in the environment.
pub(crate) fn apply(folder: &Path, github: Option<&GitHub>, resumed: bool) -> std::io::Result<()> {
    let file = token_file(folder);
    match github {
        Some(github) => {
            fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(folder)?;
            let owners: String = (github.owners.iter())
                .map(|(owner, token)| format!("{} {token}\n", owner.to_lowercase()))
                .collect();
            write_whole(&owners_file(&file), &owners, 0o600)?;
            match &github.identity {
                Some(who) => {
                    let lines = format!("{}\n{}\n", who.name.trim(), who.email.trim());
                    write_whole(&identity_file(&file), &lines, 0o600)?;
                }
                None => remove(&identity_file(&file))?,
            }
            let bin = folder.join("bin");
            fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(&bin)?;
            write_whole(&bin.join("gh"), &shim(folder), 0o700)?;
            write_whole(&file, &github.token, 0o600)
        }
        None if resumed => match folder.join("bin/gh") {
            gh if gh.exists() => write_whole(&gh, &shim(folder), 0o700),
            _ => Ok(()),
        },
        None => {
            remove(&owners_file(&file))?;
            remove(&identity_file(&file))?;
            remove(&file)
        }
    }
}

/// The variables that give github.com the tokens in a job's `folder`, through `ainkrad` at `exe`.
/// GitHub access is Core's: without a job's tokens (no `folder`, or Core sent none) git and `gh`
/// get none, never the machine's own (its keychain, its `gh` login), so a private repo fails with
/// a clear "connect GitHub" rather than working on one machine only.
pub fn env(folder: Option<&Path>, exe: &Path) -> BTreeMap<String, String> {
    let mut env = BTreeMap::from([
        ("GIT_CONFIG_COUNT".into(), "1".into()),
        ("GIT_CONFIG_KEY_0".into(), HELPER_KEY.into()),
        // Empty: forgets any helper the machine has for github.com, such as the keychain.
        ("GIT_CONFIG_VALUE_0".into(), String::new()),
    ]);
    let Some(folder) = folder else {
        return env;
    };
    let file = token_file(folder);
    // `gh` reads its login from here, not the machine user's.
    env.insert(
        "GH_CONFIG_DIR".into(),
        folder.join("gh").to_string_lossy().into_owned(),
    );
    // The GitHub account's name and email, so the agent's commits are the person's, not
    // "Claude <noreply@anthropic.com>" on a machine with no git identity (2026-12-25 walk).
    if let Ok(lines) = fs::read_to_string(identity_file(&file))
        && let [name, email] = lines.lines().collect::<Vec<_>>()[..]
    {
        for key in ["GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME"] {
            env.insert(key.into(), name.to_owned());
        }
        for key in ["GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"] {
            env.insert(key.into(), email.to_owned());
        }
    }
    if file.exists() {
        let helper = format!("!{} git-credential {}", quote(exe), quote(&file));
        env.extend([
            ("GIT_CONFIG_COUNT".into(), "3".into()),
            ("GIT_CONFIG_KEY_1".into(), HELPER_KEY.into()),
            ("GIT_CONFIG_VALUE_1".into(), helper),
            ("GIT_CONFIG_KEY_2".into(), PATH_KEY.into()),
            ("GIT_CONFIG_VALUE_2".into(), "true".into()),
        ]);
        // `gh` runs through `bin/gh`, which picks the token of the repo's owner.
        let bin = folder.join("bin");
        if bin.join("gh").exists() {
            let path = format!("{}:{}", bin.display(), crate::tools::path());
            env.insert("PATH".into(), path);
        }
    }
    env
}

/// For a shell: one argument, whatever the path holds.
pub(crate) fn quote(path: &Path) -> String {
    format!("'{}'", path.to_string_lossy().replace('\'', r"'\''"))
}

/// `ainkrad git-credential <token file> <action>`: git's credential helper protocol. For `get`
/// on `https://github.com` it answers with the token for the repo's owner, else the job's token;
/// for any other host, or `store`/`erase`, it says nothing, so git goes on as if it weren't there.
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
    let owner = asked
        .get("path")
        .and_then(|path| path.trim_start_matches('/').split('/').next())
        .map(str::to_lowercase);
    let owners = fs::read_to_string(owners_file(token_file)).unwrap_or_default();
    let own = owner.and_then(|owner| {
        (owners.lines())
            .filter_map(|line| line.split_once(' '))
            .find(|(name, _)| *name == owner)
            .map(|(_, token)| token.to_owned())
    });
    let Some(token) = own.or_else(|| fs::read_to_string(token_file).ok()) else {
        return Ok(());
    };
    writeln!(out, "username=x-access-token\npassword={}", token.trim())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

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
                owners: [("Harbor-Labs".to_owned(), "gho_harbor".to_owned())].into(),
                identity: Some(ainkrad_protocol::link::GitIdentity {
                    name: "Ada Lovelace".into(),
                    email: "7+ada@users.noreply.github.com".into(),
                }),
            }),
            false,
        )
        .unwrap();
        let file = token_file(root.path());
        // The job commits as the GitHub account, author and committer both.
        let vars = env(Some(root.path()), Path::new("/bin/ainkrad"));
        assert_eq!(vars["GIT_AUTHOR_NAME"], "Ada Lovelace");
        assert_eq!(
            vars["GIT_COMMITTER_EMAIL"],
            "7+ada@users.noreply.github.com"
        );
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
        // A repo of another owner Core has a token for gets that one.
        let harbor = "protocol=https\nhost=github.com\npath=harbor-labs/web.git\n\n";
        assert_eq!(
            ask(&file, "get", harbor),
            "username=x-access-token\npassword=gho_harbor\n"
        );
        assert_eq!(ask(&file, "get", "protocol=https\nhost=gitlab.com\n"), "");
        assert_eq!(ask(&file, "get", "protocol=http\nhost=github.com\n"), "");
        assert_eq!(ask(&file, "store", github), "");

        // `gh` runs through `bin/gh`, which picks the owner's token; the real one is next on PATH.
        let real = root.path().join("real");
        fs::create_dir_all(&real).unwrap();
        fs::write(real.join("gh"), "#!/bin/sh\necho \"$GH_TOKEN $*\"\n").unwrap();
        fs::set_permissions(real.join("gh"), fs::Permissions::from_mode(0o755)).unwrap();
        let vars = env(Some(root.path()), Path::new("/x"));
        // The token is in no environment: `bin/gh` reads it for `gh` alone.
        assert!(!vars.contains_key("GH_TOKEN"), "{vars:?}");
        assert_eq!(token(root.path()).as_deref(), Some("gho_secret"));
        assert_eq!(tokens(root.path()), ["gho_secret", "gho_harbor"]);
        let path = vars["PATH"].split(':').next().unwrap().to_owned();
        let gh = |args: &[&str]| {
            let out = std::process::Command::new("gh")
                .args(args)
                .current_dir(root.path())
                .env("PATH", format!("{path}:{}:/usr/bin:/bin", real.display()))
                .env_remove("GH_TOKEN")
                .output()
                .unwrap();
            String::from_utf8(out.stdout).unwrap()
        };
        assert_eq!(
            gh(&["pr", "list", "-R", "Harbor-Labs/web"]),
            "gho_harbor pr list -R Harbor-Labs/web\n"
        );
        assert_eq!(
            gh(&["pr", "list", "--repo=https://github.com/harbor-labs/web"])
                .split(' ')
                .next(),
            Some("gho_harbor")
        );
        // Another owner, or none: the job's own token.
        assert_eq!(
            gh(&["pr", "list", "-R", "acme/api"]).split(' ').next(),
            Some("gho_secret")
        );
        assert_eq!(
            gh(&["auth", "status"]).split(' ').next(),
            Some("gho_secret")
        );
        // A machine without the real `gh`: the wrapper says so, with how to install it.
        let only = root.path().join("only");
        fs::create_dir_all(&only).unwrap();
        for tool in ["sed", "tr", "awk"] {
            let at = ["/usr/bin", "/bin"].map(|dir| Path::new(dir).join(tool));
            let at = at.iter().find(|at| at.exists()).unwrap();
            std::os::unix::fs::symlink(at, only.join(tool)).unwrap();
        }
        let missing = std::process::Command::new("gh")
            .args(["pr", "list", "-R", "acme/api"])
            .env("PATH", format!("{path}:{}", only.display()))
            .output()
            .unwrap();
        assert_eq!(missing.status.code(), Some(127));
        let said = String::from_utf8(missing.stderr).unwrap();
        assert!(
            said.contains("gh isn't installed on this machine"),
            "{said}"
        );

        // A resumed session keeps it, and gets this version's `bin/gh` over an older one.
        fs::write(root.path().join("bin/gh"), "#!/bin/sh\nexec false\n").unwrap();
        apply(root.path(), None, true).unwrap();
        assert!(file.exists());
        assert_eq!(
            gh(&["auth", "status"]).split(' ').next(),
            Some("gho_secret")
        );
        apply(root.path(), None, false).unwrap();
        assert!(!file.exists() && !owners_file(&file).exists());
        // Without Core's token: no token, and none of the machine's own either.
        let without = env(Some(root.path()), Path::new("/x"));
        assert!(!without.contains_key("GH_TOKEN"), "{without:?}");
        assert_eq!(without["GIT_CONFIG_COUNT"], "1");
        assert_eq!(without["GIT_CONFIG_VALUE_0"], "");
        assert!(without["GH_CONFIG_DIR"].ends_with("/gh"));
        assert_eq!(ask(&file, "get", github), "");
        // A job of its own (a push, a clean) holds its tokens only while it runs.
        let held = hold(
            root.path(),
            "push-7",
            Some(&GitHub {
                token: "gho_push".into(),
                ..GitHub::default()
            }),
        )
        .unwrap();
        assert_eq!(fs::read_to_string(token_file(&held.0)).unwrap(), "gho_push");
        let gone = held.0.clone();
        drop(held);
        assert!(!gone.exists());
        // No job at all (`ainkrad machine clean`): only the machine's own helper is cleared, and
        // no file is read from wherever it runs.
        let none = env(None, Path::new("/x"));
        assert_eq!(none.len(), 3, "{none:?}");
        assert_eq!(none["GIT_CONFIG_VALUE_0"], "");
    }
}
