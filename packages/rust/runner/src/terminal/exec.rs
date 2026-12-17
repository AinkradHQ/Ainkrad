//! A terminal that runs a program instead of the login shell (`term.open` with `exec`): only an
//! allow-listed program, with the files it reads (a key, an ssh config) in a private folder that
//! its arguments name by absolute path. The folder lives as long as the terminal: [`Files`]
//! removes it when the terminal goes, and [`sweep`] removes any a killed runner left behind,
//! when the machine starts.

use std::fs::{DirBuilder, OpenOptions};
use std::io::Write;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use ainkrad_protocol::ids::TerminalId;
use ainkrad_protocol::link::term::{EXEC_PROGRAM, Exec, FILES, MAX_EXEC_FILE, MAX_EXEC_FILES};

use super::folder::plain_name;

/// Under the machine's state folder: one folder per terminal that runs a program.
const FOLDERS: &str = "term-files";

/// A terminal's private folder, removed with everything in it when dropped.
pub(super) struct Files(PathBuf);

impl Files {
    pub(super) fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for Files {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Checks `exec`, writes its files (`0600`) into a new private folder (`0700`), and returns the
/// folder and the arguments, with [`FILES`] in both replaced by the folder's path.
pub(super) fn prepare(
    dir: &Path,
    term_id: &TerminalId,
    exec: &Exec,
) -> Result<(Files, Vec<String>), String> {
    if exec.program != EXEC_PROGRAM {
        return Err(format!("This machine doesn't run `{}`.", exec.program));
    }
    if exec.files.len() > MAX_EXEC_FILES {
        return Err("Too many files for one terminal.".into());
    }
    let id = TerminalId::parse(term_id.as_str()).ok_or("That isn't a terminal id.")?;
    let root = dir.join(FOLDERS);
    let folder = root.join(id.as_str());
    // ssh pastes a config file's path into its jump command unquoted: only plain characters.
    // Checked before anything is made, so a refusal leaves nothing behind.
    let path = folder.to_str().filter(|p| {
        p.chars()
            .all(|c| c.is_ascii_alphanumeric() || "/._-".contains(c))
    });
    let Some(path) = path.map(str::to_owned) else {
        return Err(format!(
            "This machine's folder {} has spaces or symbols in its path, which ssh can't take: set AINKRAD_MACHINE_DIR to a plain one.",
            dir.display()
        ));
    };
    DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&root)
        .map_err(io)?;
    DirBuilder::new().mode(0o700).create(&folder).map_err(io)?;
    // From here on, a failure removes the folder.
    let files = Files(folder);
    for file in &exec.files {
        let name = plain_name(&file.name)?;
        // A file named like the program could run in its place from a `.` on PATH.
        if name == EXEC_PROGRAM || file.content.len() > MAX_EXEC_FILE {
            return Err(format!("`{name}` can't be one of its files."));
        }
        OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(files.path().join(name))
            .and_then(|mut f| f.write_all(file.content.replace(FILES, &path).as_bytes()))
            .map_err(io)?;
    }
    let args = exec.args.iter().map(|a| a.replace(FILES, &path)).collect();
    Ok((files, args))
}

/// Removes every terminal's folder: none is in use when the machine starts.
pub(super) fn sweep(dir: &Path) {
    let _ = std::fs::remove_dir_all(dir.join(FOLDERS));
}

fn io(error: std::io::Error) -> String {
    format!("Couldn't write the terminal's files: {error}")
}

#[cfg(test)]
mod tests {
    use super::*;
    use ainkrad_protocol::link::term::ExecFile;
    use std::os::unix::fs::PermissionsExt;

    fn exec(program: &str, files: &[(&str, &str)]) -> Exec {
        Exec {
            program: program.into(),
            args: vec![],
            files: (files.iter())
                .map(|(name, content)| ExecFile {
                    name: (*name).into(),
                    content: (*content).into(),
                })
                .collect(),
        }
    }

    #[test]
    fn files_are_private_and_go_with_the_terminal() {
        let dir = tempfile::tempdir().unwrap();
        let mut sent = exec(
            "ssh",
            &[
                ("key", "secret"),
                ("ssh_config", "IdentityFile \"{files}/key\""),
            ],
        );
        sent.args = vec!["-i".into(), "{files}/key".into()];
        let (files, args) = prepare(dir.path(), &TerminalId::generate(), &sent).unwrap();
        let folder = files.path().to_str().unwrap().to_owned();
        assert_eq!(args, ["-i".to_owned(), format!("{folder}/key")]);
        assert_eq!(
            std::fs::read_to_string(files.path().join("ssh_config")).unwrap(),
            format!("IdentityFile \"{folder}/key\"")
        );
        let mode = |p: &Path| std::fs::metadata(p).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode(files.path()), 0o700);
        assert_eq!(mode(&files.path().join("key")), 0o600);
        assert_eq!(
            std::fs::read_to_string(files.path().join("key")).unwrap(),
            "secret"
        );
        let path = files.path().to_owned();
        drop(files);
        assert!(!path.exists());
    }

    #[test]
    fn other_programs_and_odd_names_are_refused_and_leave_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let id = TerminalId::generate();
        let refused = |e: Exec| prepare(dir.path(), &id, &e).err().unwrap();
        assert!(refused(exec("sh", &[])).contains("doesn't run `sh`"));
        for name in ["../key", "a/b", "..", "ssh", ""] {
            refused(exec("ssh", &[(name, "x")]));
        }
        refused(exec("ssh", &[("key", &"x".repeat(MAX_EXEC_FILE + 1))]));
        let folder = dir.path().join(FOLDERS).join(id.as_str());
        assert!(!folder.exists(), "a refused open leaves no folder");
        assert!(prepare(dir.path(), &"trm_../x".to_owned().into(), &exec("ssh", &[])).is_err());
        let spaced = dir.path().join("Application Support");
        let error = prepare(&spaced, &id, &exec("ssh", &[])).err().unwrap();
        assert!(error.contains("AINKRAD_MACHINE_DIR"), "{error}");
        assert!(!spaced.exists(), "a refused folder isn't made");
        // The most files an exec carries (a key behind 3 jump hosts with keys) are taken.
        let most: Vec<(String, &str)> = (0..MAX_EXEC_FILES)
            .map(|i| (format!("f{i}"), "x"))
            .collect();
        let most: Vec<(&str, &str)> = most.iter().map(|(n, c)| (n.as_str(), *c)).collect();
        assert!(prepare(dir.path(), &TerminalId::generate(), &exec("ssh", &most)).is_ok());
        let many: Vec<(String, &str)> = (0..=MAX_EXEC_FILES)
            .map(|i| (format!("f{i}"), "x"))
            .collect();
        let many: Vec<(&str, &str)> = many.iter().map(|(n, c)| (n.as_str(), *c)).collect();
        refused(exec("ssh", &many));
        sweep(dir.path());
        assert!(!dir.path().join(FOLDERS).exists());
    }
}
