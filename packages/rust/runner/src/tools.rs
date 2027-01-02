//! Agents a machine is missing, installed into its own folder with no administrator rights: a
//! pinned Node from nodejs.org (checked against the checksum built in here), then the agent's
//! pinned npm package, or for Antigravity its pinned `agy` build from Google.
//! Everything lives in `<state>/tools`, which every agent finds first on its `PATH`.

use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Mutex, PoisonError};
use std::time::Duration;

use ainkrad_protocol::api::tools::TOOLS;

use crate::acp::kept_env;
use crate::join::tls_config;
use crate::state::State;

/// The Node every install uses: an LTS, which every agent's package supports. A new one updates
/// the checksums from its release's `SHASUMS256.txt` too.
const NODE: &str = "v22.24.0";

/// The checksum of each Node build a machine can use, by Node's name for its platform.
const NODE_SHA256: &[(&str, &str)] = &[
    (
        "darwin-arm64",
        "3c50870c74752340f1413be9b5005f1b1d71dbbe8e1a890a9425568614a75b5b",
    ),
    (
        "darwin-x64",
        "c31d8e8e0312aa534472f9bbc08745cc00df11ec32038a29a52c34a486478741",
    ),
    (
        "linux-arm64",
        "c43161714546e5d65752727747aa2cec49248b03429bc26d406a8c1b097cee85",
    ),
    (
        "linux-x64",
        "041b90ba23e6cdf953295aa9eb437e4eba1e161eb492d52b63c1860ae428a463",
    ),
];

/// The `agy` every Antigravity install uses, then updated by agy itself. A new one takes each
/// build's `url` and `sha512` from Google's manifests (`<AGY_MANIFESTS>/<platform>.json`).
const AGY: &str = "1.6.4-4620199824064512";
/// `agy`'s build for each platform (Node's names, see [`platform`]): its file in Google's bucket,
/// whose folder takes `arm` for `arm64`, and its checksum.
const AGY_BUILDS: &[(&str, &str, &str)] = &[
    (
        "darwin-arm64",
        "cli_mac_arm64",
        "e250fdfbb7203499e66f1516668378a42695ce4500808cfc2bed571579c0f567d66fd7918c60782021685642cf4ac1ccb371f8785e5b3c69b6ea97b6b43c31e9",
    ),
    (
        "darwin-x64",
        "cli_mac_x64",
        "722eef2cb110c311eda0ea161cc87234d87591f52c3af3c87f4f1c64071fd4cbcf273ac4f4670f06d2f17dfc2dfaa493c0eccf3b672d58e97453da4eddc68d3e",
    ),
    (
        "linux-arm64",
        "cli_linux_arm64",
        "4ccca64dd7eb8aafcc0513350f4d7f3b46c71c2a71751eca329a0c492b4c59fe627d9e741786dcba0fb02c70143747392eb1380573ce0629690868afee409265",
    ),
    (
        "linux-x64",
        "cli_linux_x64",
        "ec5844c3130cd78b9ccdb10ec9bf6f6ec960933b4cc3efe7c23c6a80b4635591d2a4b3cc9d8e25c5afe0b60adddca3452cbea67112bade42f09240ad5e1d3272",
    ),
];

/// The npm packages each agent the machine can install needs after Node; None for one it can't.
/// Claude Code and Codex start through `npx`, which fetches their ACP adapter, so Node is all they
/// need. Antigravity (`gemini`) has none: [`install`] downloads its one binary, with no Node.
pub fn packages(agent: &str) -> Option<&'static [&'static str]> {
    match agent {
        "claude" | "codex" | "gemini" => Some(&[]),
        "opencode" => Some(&["opencode-ai@1.19.6"]),
        _ => None,
    }
}

/// Fills npx's cache for an agent started as `npx -y <package> …`, with no time limit: the agent check stops at 180 s,
/// and on a slow server the first download ran past it every time, leaving a half-written npx folder that made every
/// later try fail too (2026-12-25 walk). A broken folder of the package is removed and the fetch tried once more.
/// Blocking. True when an npx agent's package is in the cache now.
pub fn warm_npx(command: &[String]) -> bool {
    let Some(package) = (match command {
        [npx, rest @ ..] if npx == "npx" => rest.iter().find(|arg| !arg.starts_with('-')),
        _ => None,
    }) else {
        return false;
    };
    let fetch = || {
        Command::new("npm")
            .args(["exec", "--yes", "--prefer-offline", "--package"])
            .arg(package)
            .args(["--", "node", "--version"])
            .env_clear()
            .envs(kept_env())
            .env("PATH", path())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .status()
            .is_ok_and(|status| status.success())
    };
    if fetch() {
        return true;
    }
    // ponytail: npm's default cache folder only; follow `npm config get cache` if someone moves it.
    let name = package
        .rsplit_once('@')
        .filter(|(n, _)| !n.is_empty())
        .map_or(package.as_str(), |(n, _)| n);
    let npx = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default()
        .join(".npm/_npx");
    // A folder npm never finished has no package.json (it is written last); else it names the package.
    // ponytail: one npx folder still being filled by another start would be taken too; npx just fills it again.
    for entry in fs::read_dir(&npx).into_iter().flatten().flatten() {
        let broken = match fs::read_to_string(entry.path().join("package.json")) {
            Ok(text) => text.contains(name),
            Err(_) => true,
        };
        if broken {
            let _ = fs::remove_dir_all(entry.path());
        }
    }
    let fetched = fetch();
    if !fetched {
        tracing::warn!(package, "npm couldn't fetch the agent ahead of its check");
    }
    fetched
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

/// The command-line tools an AI Session reaches for that are on an agent's `PATH` here, of the ones
/// looked for ([`TOOLS`]). Core shows what a machine lacks and picks a machine that has what a
/// project needs: without `gh` every pull request and CI read ended in `gh: not found`, and a Go
/// test run went to a machine with no Go (2027-01-01 walk).
// ponytail: a file of that name on the PATH counts, unasked: running each for its version can
// open macOS's "install the developer tools" dialog from a background machine. Ask the tools
// once that is ruled out.
pub fn found() -> Vec<String> {
    let path = path();
    TOOLS
        .into_iter()
        .filter(|tool| std::env::split_paths(&path).any(|dir| dir.join(tool).is_file()))
        .map(str::to_owned)
        .collect()
}

fn with_tools(tools: &Path, inherited: &str) -> String {
    let own = [
        tools.join("bin"),
        tools.join("npm/bin"),
        tools.join("node/bin"),
    ];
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
    if agent == "gemini" {
        return agy(tools);
    }
    let node = node(tools)?;
    for package in packages {
        let npm = node.join("npm");
        let out = Command::new(&npm)
            .args(["install", "--global", "--no-fund", "--no-audit", "--prefix"])
            .arg(tools.join("npm"))
            .arg(package)
            // Its install scripts get what an agent gets, never the machine's tokens.
            .env_clear()
            .envs(kept_env())
            .env(
                "PATH",
                with_tools(tools, &std::env::var("PATH").unwrap_or_default()),
            )
            .output()
            .map_err(|e| format!("npm didn't start: {e}"))?;
        if !out.status.success() {
            let said = String::from_utf8_lossy(&out.stderr);
            let reason = npm_reason(&said)
                .or_else(|| {
                    said.lines()
                        .rev()
                        .map(str::trim)
                        .find(|line| !line.is_empty())
                })
                .unwrap_or("it gave no reason");
            return Err(format!("npm couldn't install {package}: {reason}"));
        }
    }
    Ok(())
}

/// npm's own reason, from text holding its errors: the first `npm error` line that isn't a `code`/`syscall`/`errno`
/// field. Its last line only points at a log file on the machine ("A complete log of this run can be found in: …",
/// 2026-12-27 walk). None when npm said nothing.
pub(crate) fn npm_reason(text: &str) -> Option<&str> {
    let lines = || {
        text.lines()
            .filter_map(|line| line.trim().strip_prefix("npm error"))
            .map(str::trim)
            .filter(|line| !line.is_empty())
    };
    lines()
        .find(|line| {
            !["code ", "syscall ", "errno "]
                .iter()
                .any(|field| line.starts_with(field))
        })
        .or_else(|| lines().next())
}

/// `agy` in `tools/bin`, from the pinned build; agy keeps itself up to date after.
fn agy(tools: &Path) -> Result<(), String> {
    let (folder, file, sum) = agy_build().ok_or("Antigravity has no build for this computer.")?;
    let archive = get(&format!(
        "https://storage.googleapis.com/antigravity-public/antigravity-cli/{AGY}/{folder}/{file}.tar.gz"
    ))?;
    if sha512(&archive) != sum {
        return Err("Antigravity's download doesn't match its checksum.".into());
    }
    let bin = tools.join("bin");
    fs::create_dir_all(&bin).map_err(|e| format!("Couldn't make {}: {e}", bin.display()))?;
    let saved = tools.join("agy.tar.gz");
    fs::write(&saved, &archive).map_err(|e| format!("Couldn't save Antigravity: {e}"))?;
    // The archive holds one file, `antigravity`.
    let tar = Command::new("tar")
        .arg("-xzf")
        .arg(&saved)
        .arg("-C")
        .arg(&bin)
        .arg("antigravity")
        .status();
    let _ = fs::remove_file(&saved);
    if !tar.is_ok_and(|status| status.success()) {
        return Err("Couldn't unpack Antigravity.".into());
    }
    fs::rename(bin.join("antigravity"), bin.join("agy"))
        .map_err(|e| format!("Couldn't put Antigravity in place: {e}"))
}

/// This computer's `agy` build: its folder and file in Google's bucket, and its checksum.
fn agy_build() -> Option<(String, &'static str, &'static str)> {
    let platform = platform()?;
    let (_, file, sum) = AGY_BUILDS.iter().find(|(name, ..)| *name == platform)?;
    Some((platform.replace("arm64", "arm"), *file, *sum))
}

/// This computer as Node names it (`darwin-arm64`, `linux-x64`); None for one Ainkrad doesn't serve.
fn platform() -> Option<String> {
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

/// Node's `bin` folder in `tools`, downloaded the first time.
fn node(tools: &Path) -> Result<PathBuf, String> {
    let bin = tools.join("node/bin");
    if bin.join("node").exists() {
        return Ok(bin);
    }
    let (platform, sum) = node_build().ok_or("Node has no build for this computer.")?;
    let name = format!("node-{NODE}-{platform}");
    let archive = get(&format!("https://nodejs.org/dist/{NODE}/{name}.tar.gz"))?;
    if sha256(&archive) != sum {
        return Err("Node's download doesn't match its checksum.".into());
    }
    let unpacked = tools.join(&name);
    let saved = tools.join(format!("{name}.tar.gz"));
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

/// Node's name for this computer, like `darwin-arm64`, and its build's checksum.
fn node_build() -> Option<(&'static str, &'static str)> {
    let platform = platform()?;
    NODE_SHA256
        .iter()
        .copied()
        .find(|(name, _)| *name == platform)
}

/// The body at `url`, over HTTPS checked against the system's roots.
pub(crate) fn get(url: &str) -> Result<Vec<u8>, String> {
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
    digest(&aws_lc_rs::digest::SHA256, bytes)
}

fn sha512(bytes: &[u8]) -> String {
    digest(&aws_lc_rs::digest::SHA512, bytes)
}

fn digest(algorithm: &'static aws_lc_rs::digest::Algorithm, bytes: &[u8]) -> String {
    crate::text::hex(aws_lc_rs::digest::digest(algorithm, bytes).as_ref())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_tools_come_first_on_path() {
        let path = with_tools(Path::new("/m/tools"), "/usr/bin:/bin");
        assert_eq!(
            path,
            "/m/tools/bin:/m/tools/npm/bin:/m/tools/node/bin:/usr/bin:/bin"
        );
        assert_eq!(
            with_tools(Path::new("/t"), ""),
            "/t/bin:/t/npm/bin:/t/node/bin"
        );
    }

    #[test]
    fn this_computer_has_a_pinned_node() {
        let (_, sum) = node_build().unwrap();
        assert_eq!(sum.len(), 64);
        let (folder, file, sum) = agy_build().unwrap();
        assert_eq!(sum.len(), 128);
        // Google's folders say `arm` where its files and Node say `arm64`.
        assert!(!folder.ends_with("arm64") && file.starts_with("cli_"));
    }

    #[test]
    fn only_known_agents_install() {
        assert_eq!(packages("gemini"), Some(&[][..]));
        assert_eq!(packages("claude"), Some(&[][..]));
        assert_eq!(packages("my-own-agent"), None);
        assert_eq!(
            sha256(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn npm_reason_skips_fields_and_the_log_line() {
        let said = "npm error code ECONNREFUSED\nnpm error syscall connect\nnpm error errno ECONNREFUSED\n\
            npm error FetchError: request to http://127.0.0.1:9/x failed, reason: connect ECONNREFUSED\n\
            npm error A complete log of this run can be found in: /tmp/log";
        assert_eq!(
            npm_reason(said),
            Some(
                "FetchError: request to http://127.0.0.1:9/x failed, reason: connect ECONNREFUSED"
            )
        );
        assert_eq!(
            npm_reason("npm warn deprecated\nnpm error code E404\n"),
            Some("code E404")
        );
        assert_eq!(npm_reason("node: bad option"), None);
    }

    /// The real thing: Node from nodejs.org, then OpenCode from npm, and agy from Google. Needs
    /// the network: `ak test runner install_for_real -- --ignored`.
    #[test]
    #[ignore = "downloads Node, an npm package and agy"]
    fn install_for_real() {
        let root = tempfile::tempdir().unwrap();
        let tools = root.path().join("tools");
        for (agent, program) in [("opencode", "npm/bin/opencode"), ("gemini", "bin/agy")] {
            install(agent, &tools).unwrap();
            let version = Command::new(tools.join(program))
                .arg("--version")
                .env("PATH", with_tools(&tools, "/usr/bin:/bin"))
                .output()
                .unwrap();
            assert!(version.status.success(), "{agent}: {version:?}");
        }
        // Node is kept: a second agent installs without downloading it again.
        install("claude", &tools).unwrap();
    }
}
