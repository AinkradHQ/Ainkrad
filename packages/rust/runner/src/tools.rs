//! Agents a machine is missing, installed into its own folder with no administrator rights: Node
//! from nodejs.org (checked against the release's `SHASUMS256.txt`), then the agent's npm package.
//! Everything lives in `<state>/tools`, which every agent finds first on its `PATH`.

use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Mutex, PoisonError};
use std::time::Duration;

use crate::join::tls_config;
use crate::state::State;

/// Node's newest release of this line: an LTS, which every agent's package supports.
const NODE: &str = "https://nodejs.org/dist/latest-v22.x";

/// What installs each agent the machine knows: Node first, then these npm packages. Claude Code
/// and Codex start through `npx`, which fetches their ACP adapter, so Node is all they need.
pub fn packages(agent: &str) -> Option<&'static [&'static str]> {
    match agent {
        "claude" | "codex" => Some(&[]),
        "gemini" => Some(&["@google/gemini-cli"]),
        "opencode" => Some(&["opencode-ai"]),
        _ => None,
    }
}

/// The tools folder in a machine's state folder.
pub fn dir(state: &Path) -> PathBuf {
    state.join("tools")
}

/// `PATH` for an agent: what the tools folder installed comes first.
pub fn path() -> String {
    let inherited = std::env::var("PATH").unwrap_or_default();
    match State::locate() {
        Ok(state) => with_tools(&dir(state.dir()), &inherited),
        Err(_) => inherited,
    }
}

fn with_tools(tools: &Path, inherited: &str) -> String {
    let own = [tools.join("npm/bin"), tools.join("node/bin")];
    let own = own.iter().map(|dir| dir.display().to_string());
    own.chain((!inherited.is_empty()).then(|| inherited.to_owned()))
        .collect::<Vec<_>>()
        .join(":")
}

/// One install at a time: two would download and move the same Node folder.
static INSTALLING: Mutex<()> = Mutex::new(());

/// Installs `agent` into `tools`: Node unless it is there, then the agent's packages. Blocking.
pub fn install(agent: &str, tools: &Path) -> Result<(), String> {
    let packages = packages(agent).ok_or_else(|| format!("Ainkrad can't install `{agent}`."))?;
    let _one = INSTALLING.lock().unwrap_or_else(PoisonError::into_inner);
    fs::create_dir_all(tools).map_err(|e| format!("Couldn't make {}: {e}", tools.display()))?;
    let node = node(tools)?;
    for package in packages {
        let npm = node.join("npm");
        let out = Command::new(&npm)
            .args(["install", "--global", "--no-fund", "--no-audit", "--prefix"])
            .arg(tools.join("npm"))
            .arg(package)
            .env(
                "PATH",
                with_tools(tools, &std::env::var("PATH").unwrap_or_default()),
            )
            .output()
            .map_err(|e| format!("npm didn't start: {e}"))?;
        if !out.status.success() {
            let said = String::from_utf8_lossy(&out.stderr);
            let last = said
                .lines()
                .rev()
                .find(|line| !line.trim().is_empty())
                .unwrap_or("");
            return Err(format!("npm couldn't install {package}: {last}"));
        }
    }
    Ok(())
}

/// Node's `bin` folder in `tools`, downloaded the first time.
fn node(tools: &Path) -> Result<PathBuf, String> {
    let bin = tools.join("node/bin");
    if bin.join("node").exists() {
        return Ok(bin);
    }
    let platform = node_platform().ok_or("Node has no build for this computer.")?;
    let sums = String::from_utf8(get(&format!("{NODE}/SHASUMS256.txt"))?)
        .map_err(|_| "Node's checksums aren't text.")?;
    let (sum, file) =
        asset(&sums, &platform).ok_or_else(|| format!("Node has no {platform} build."))?;
    let archive = get(&format!("{NODE}/{file}"))?;
    if sha256(&archive) != sum {
        return Err("Node's download doesn't match its checksum.".into());
    }
    let unpacked = tools.join(file.trim_end_matches(".tar.gz"));
    let saved = tools.join(file);
    fs::write(&saved, &archive).map_err(|e| format!("Couldn't save Node: {e}"))?;
    let tar = Command::new("tar")
        .arg("-xzf")
        .arg(&saved)
        .arg("-C")
        .arg(tools)
        .status();
    let _ = fs::remove_file(&saved);
    if !tar.is_ok_and(|status| status.success()) {
        return Err("Couldn't unpack Node.".into());
    }
    let _ = fs::remove_dir_all(tools.join("node"));
    fs::rename(&unpacked, tools.join("node"))
        .map_err(|e| format!("Couldn't put Node in place: {e}"))?;
    Ok(bin)
}

/// Node's name for this computer, like `darwin-arm64`.
fn node_platform() -> Option<String> {
    let os = match std::env::consts::OS {
        "macos" => "darwin",
        "linux" => "linux",
        _ => return None,
    };
    let arch = match std::env::consts::ARCH {
        "aarch64" => "arm64",
        "x86_64" => "x64",
        _ => return None,
    };
    Some(format!("{os}-{arch}"))
}

/// The checksum and name of the `.tar.gz` for `platform` in a `SHASUMS256.txt`.
fn asset<'a>(sums: &'a str, platform: &str) -> Option<(&'a str, &'a str)> {
    let suffix = format!("-{platform}.tar.gz");
    sums.lines()
        .filter_map(|line| line.split_once("  "))
        .find(|(_, file)| file.starts_with("node-v") && file.ends_with(&suffix))
}

fn get(url: &str) -> Result<Vec<u8>, String> {
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .tls_config(tls_config())
        .timeout_global(Some(Duration::from_secs(600)))
        .build()
        .into();
    let mut bytes = Vec::new();
    agent
        .get(url)
        .call()
        .map_err(|e| format!("Couldn't download {url}: {e}"))?
        .into_body()
        .into_reader()
        .read_to_end(&mut bytes)
        .map_err(|e| format!("Couldn't download {url}: {e}"))?;
    Ok(bytes)
}

fn sha256(bytes: &[u8]) -> String {
    aws_lc_rs::digest::digest(&aws_lc_rs::digest::SHA256, bytes)
        .as_ref()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_tools_come_first_on_path() {
        let path = with_tools(Path::new("/m/tools"), "/usr/bin:/bin");
        assert_eq!(path, "/m/tools/npm/bin:/m/tools/node/bin:/usr/bin:/bin");
        assert_eq!(with_tools(Path::new("/t"), ""), "/t/npm/bin:/t/node/bin");
    }

    #[test]
    fn node_s_archive_is_found_by_platform() {
        let sums = "aa  node-v22.1.0-darwin-arm64.tar.xz\nbb  node-v22.1.0-darwin-arm64.tar.gz\n\
                    cc  node-v22.1.0-linux-x64.tar.gz\ndd  node-v22.1.0-headers.tar.gz\n";
        assert_eq!(
            asset(sums, "darwin-arm64"),
            Some(("bb", "node-v22.1.0-darwin-arm64.tar.gz"))
        );
        assert_eq!(
            asset(sums, "linux-x64"),
            Some(("cc", "node-v22.1.0-linux-x64.tar.gz"))
        );
        assert_eq!(asset(sums, "linux-arm64"), None);
    }

    #[test]
    fn only_known_agents_install() {
        assert_eq!(packages("gemini"), Some(&["@google/gemini-cli"][..]));
        assert_eq!(packages("claude"), Some(&[][..]));
        assert_eq!(packages("my-own-agent"), None);
        assert_eq!(
            sha256(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    /// The real thing: Node from nodejs.org, then Gemini CLI from npm. Needs the network:
    /// `ak test runner install_for_real -- --ignored`.
    #[test]
    #[ignore = "downloads Node and an npm package"]
    fn install_for_real() {
        let root = tempfile::tempdir().unwrap();
        let tools = root.path().join("tools");
        install("gemini", &tools).unwrap();
        let version = Command::new(tools.join("npm/bin/gemini"))
            .arg("--version")
            .env("PATH", with_tools(&tools, "/usr/bin:/bin"))
            .output()
            .unwrap();
        assert!(version.status.success(), "{version:?}");
        // Node is kept: a second agent installs without downloading it again.
        install("claude", &tools).unwrap();
    }
}
