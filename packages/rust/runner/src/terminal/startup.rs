//! A terminal's shell keeps Core's `gh` first. A login shell's own startup files often put
//! another `gh` ahead of it (Homebrew's `shellenv` does), so the shell starts with startup files
//! of ours, in the job's GitHub folder, that run the person's own and then put `bin/gh` first
//! again. Shells this doesn't know start as before.

use std::fs;
use std::path::Path;

use crate::github::{quote, write_whole};

/// How the shell starts instead of `-l`, and what it gets in its environment.
pub(super) struct Startup {
    pub(super) args: Vec<String>,
    pub(super) env: Vec<(String, String)>,
}

/// The startup for `shell` when the job's GitHub folder `github` has `bin/gh`.
pub(super) fn keeping_gh(shell: &Path, github: &Path) -> Option<Startup> {
    let bin = github.join("bin");
    if !bin.join("gh").exists() {
        return None;
    }
    let env = vec![("AINKRAD_GH_BIN".to_owned(), bin.display().to_string())];
    let name = shell.file_name()?.to_str()?;
    let args = match name {
        "zsh" => {
            let ours = github.join("zsh");
            zsh_files(&ours).ok()?;
            let mut env = env;
            env.push(("ZDOTDIR".to_owned(), ours.display().to_string()));
            return Some(Startup {
                args: vec!["-l".to_owned()],
                env,
            });
        }
        "bash" => {
            let rc = github.join("bashrc");
            write_whole(&rc, BASHRC, 0o600).ok()?;
            vec![
                "--rcfile".to_owned(),
                rc.display().to_string(),
                "-i".to_owned(),
            ]
        }
        // Runs after fish's own config.
        "fish" => vec![
            "-l".to_owned(),
            "-C".to_owned(),
            "set -gx PATH $AINKRAD_GH_BIN $PATH; set -e AINKRAD_GH_BIN".to_owned(),
        ],
        _ => return None,
    };
    Some(Startup { args, env })
}

/// What a login bash reads, then `gh` first.
const BASHRC: &str = r#"# Ainkrad: your own login startup, then Core's gh first.
[ -r /etc/profile ] && . /etc/profile
for f in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
  [ -r "$f" ] && { . "$f"; break; }
done
PATH="$AINKRAD_GH_BIN:$PATH"
unset AINKRAD_GH_BIN
"#;

/// zsh reads each startup file from `$ZDOTDIR`: each of ours runs the person's own (from their
/// `ZDOTDIR`, which their `.zshenv` may set), and `.zlogin`, the last, gives `ZDOTDIR` back.
fn zsh_files(ours: &Path) -> std::io::Result<()> {
    fs::create_dir_all(ours)?;
    let back = format!("ZDOTDIR={}", quote(ours));
    let first = "path=(\"$AINKRAD_GH_BIN\" ${path:#$AINKRAD_GH_BIN})";
    let own = |file: &str| format!("[ -r \"$ZDOTDIR/{file}\" ] && . \"$ZDOTDIR/{file}\"");
    let files = [
        (
            ".zshenv",
            format!(
                "ZDOTDIR=$HOME\n{}\nAINKRAD_ZDOTDIR=$ZDOTDIR\n{back}\n",
                own(".zshenv")
            ),
        ),
        (
            ".zprofile",
            format!("ZDOTDIR=$AINKRAD_ZDOTDIR\n{}\n{back}\n", own(".zprofile")),
        ),
        (
            ".zshrc",
            format!(
                "ZDOTDIR=$AINKRAD_ZDOTDIR\n{}\n{back}\n{first}\n",
                own(".zshrc")
            ),
        ),
        (
            ".zlogin",
            format!(
                "ZDOTDIR=$AINKRAD_ZDOTDIR\n{}\n{first}\n[ \"$ZDOTDIR\" = \"$HOME\" ] && unset ZDOTDIR\nunset AINKRAD_ZDOTDIR AINKRAD_GH_BIN\n",
                own(".zlogin")
            ),
        ),
    ];
    for (name, body) in files {
        let body = format!("# Ainkrad: your own {name}, then Core's gh first.\n{body}");
        write_whole(&ours.join(name), &body, 0o600)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    /// A login shell whose profile puts another `gh` first still finds Core's.
    #[test]
    fn the_shell_finds_cores_gh_after_its_profile() {
        let root = tempfile::tempdir().unwrap();
        let (home, github, brew) = (
            root.path().join("home"),
            root.path().join("github"),
            root.path().join("brew"),
        );
        for dir in [&home, &github.join("bin"), &brew] {
            fs::create_dir_all(dir).unwrap();
        }
        for gh in [github.join("bin/gh"), brew.join("gh")] {
            fs::write(&gh, "#!/bin/sh\n").unwrap();
            fs::set_permissions(&gh, fs::Permissions::from_mode(0o755)).unwrap();
        }
        let profile = format!("export PATH='{}':$PATH\nOWN=yes\n", brew.display());
        for file in [".zprofile", ".bash_profile"] {
            fs::write(home.join(file), &profile).unwrap();
        }
        for shell in ["/bin/zsh", "/bin/bash"] {
            if !Path::new(shell).exists() {
                continue;
            }
            let startup = keeping_gh(Path::new(shell), &github).unwrap();
            let out = std::process::Command::new(shell)
                .args(&startup.args)
                .args(["-c", "echo \"$(command -v gh) $OWN\""])
                .env_clear()
                .env("HOME", &home)
                .env(
                    "PATH",
                    format!("{}:/usr/bin:/bin", github.join("bin").display()),
                )
                .envs(startup.env)
                .output()
                .unwrap();
            let said = String::from_utf8_lossy(&out.stdout);
            assert_eq!(
                said.trim(),
                format!("{} yes", github.join("bin/gh").display()),
                "{shell}: {}",
                String::from_utf8_lossy(&out.stderr)
            );
        }
        // No wrapper (no token): the shell starts as before.
        assert!(keeping_gh(Path::new("/bin/zsh"), &home).is_none());
    }
}
