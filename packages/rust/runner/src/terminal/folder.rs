//! Where a terminal starts, from what Core resolved: the home folder, a session's worktree or a
//! project's checkout. Names from Core become path parts, so each is checked first.

use std::path::{Path, PathBuf};
use std::time::Duration;

use ainkrad_protocol::ids::{ProjectId, SessionId};
use ainkrad_protocol::link::term::Folder;

use crate::workspace::Workspace;

/// The folder for `folder`. A project's checkout uses the GitHub token Core sent for terminal
/// `term` (see [`github`]); its clone or fetch that stalls for `within` gives up (and the git
/// lock with it).
pub(super) fn resolve(
    dir: &Path,
    folder: &Folder,
    term: &str,
    within: Duration,
) -> Result<PathBuf, String> {
    let workspace = Workspace::at(dir);
    match folder {
        Folder::Home => std::env::var_os("HOME")
            .map(PathBuf::from)
            .ok_or_else(|| "This machine has no home folder (HOME isn't set).".into()),
        Folder::Session { id, repo } => {
            let id = SessionId::parse(id.as_str()).ok_or("That isn't an AI Session id.")?;
            let mut path = workspace.worktree(id.as_str());
            if let Some(repo) = repo {
                path.push(plain_name(repo)?);
            }
            if path.is_dir() {
                Ok(path)
            } else {
                Err("This AI Session has no folder on this machine.".into())
            }
        }
        Folder::Project {
            id,
            repo,
            url,
            base,
        } => {
            let id = ProjectId::parse(id.as_str()).ok_or("That isn't a project id.")?;
            let key = format!("terminals/{id}/{}", plain_name(repo)?);
            workspace
                .prepare_project(&key, url, base, term, within)
                .map_err(|e| e.to_string())
        }
    }
}

/// The GitHub folder a terminal's git uses: its own for a project (Core's token in `open`), its
/// session's for a session's folder; none in Home, which keeps the machine's own setup.
pub(super) fn github(dir: &Path, folder: &Folder, term: &str) -> Option<PathBuf> {
    match folder {
        Folder::Home => None,
        Folder::Project { .. } => Some(crate::github::folder(dir, term)),
        Folder::Session { id, .. } => Some(crate::github::folder(dir, id.as_str())),
    }
}

/// A repo name as one folder name.
pub(super) fn plain_name(name: &str) -> Result<&str, String> {
    let ok = !name.is_empty()
        && name != "."
        && name != ".."
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c));
    ok.then_some(name)
        .ok_or_else(|| format!("`{name}` can't name a repo's folder."))
}
