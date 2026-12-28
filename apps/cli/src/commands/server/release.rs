//! The binaries an install or update brings: a folder or a tarball with `ainkrad-core`, maybe
//! `ainkrad`, and the `SHA256SUMS` they are checked against. `ak core package` makes one.

use std::fs;
use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
use std::path::{Path, PathBuf};

use ainkrad_runner::{Error, Result};

use super::system::{fail, io, replace, run};

/// Checked binaries, in a private folder that goes away with this.
pub struct Offer {
    folder: PathBuf,
    /// `ainkrad-core`.
    pub core: PathBuf,
    /// Its build, like `0.1.0 (9a14039f2c1b)`.
    pub build: String,
    /// `ainkrad`, when it came along.
    pub cli: Option<PathBuf>,
}

impl Drop for Offer {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.folder);
    }
}

/// Copies the binaries of `from` into a fresh folder under `parent`, checks the copies and runs
/// the new Core's `--version`, so a build for another processor stops here.
pub fn take(from: &Path, parent: &Path) -> Result<Offer> {
    let folder = parent.join(format!(".incoming-{}", std::process::id()));
    let _ = fs::remove_dir_all(&folder);
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&folder)
        .map_err(|source| io(&folder, source))?;
    // From here on, an early return removes the folder.
    let mut offer = Offer {
        core: folder.join("ainkrad-core"),
        cli: None,
        build: String::new(),
        folder,
    };
    let folder = offer.folder.clone();
    if from.is_dir() {
        for name in ["SHA256SUMS", "ainkrad-core", "ainkrad"] {
            let file = from.join(name);
            if file.is_file() {
                fs::copy(&file, folder.join(name)).map_err(|source| io(&file, source))?;
            }
        }
    } else if from.is_file() {
        let (tarball, into) = (from.to_string_lossy(), folder.to_string_lossy());
        // Only these names, whatever else is in it.
        let args = [
            "-xzf",
            &tarball,
            "-C",
            &into,
            "--no-same-owner",
            "SHA256SUMS",
            "ainkrad-core",
        ];
        run("tar", &args).or_else(|error| {
            fail(format!(
                "{tarball} isn't a package with ainkrad-core and SHA256SUMS: {error}"
            ))
        })?;
        // `ainkrad` is optional.
        let _ = run(
            "tar",
            &["-xzf", &tarball, "-C", &into, "--no-same-owner", "ainkrad"],
        );
    } else {
        return fail(format!("There is nothing at {}.", from.display()));
    }
    let sums = fs::read_to_string(folder.join("SHA256SUMS")).or_else(|_| {
        fail(format!(
            "{} has no SHA256SUMS to check the binaries against.",
            from.display()
        ))
    })?;
    if !offer.core.is_file() {
        return fail(format!("{} has no ainkrad-core.", from.display()));
    }
    check(&offer.core, &sums)?;
    let cli = folder.join("ainkrad");
    if cli.is_file() {
        check(&cli, &sums)?;
        offer.cli = Some(cli);
    }
    offer.build = build(&offer.core).or_else(|error| {
        fail(format!(
            "The new ainkrad-core doesn't run on this server ({}): {error}. Build one for it: ak core package",
            std::env::consts::ARCH
        ))
    })?;
    Ok(offer)
}

/// Checks a file against its line in `SHA256SUMS`, and makes it runnable.
fn check(file: &Path, sums: &str) -> Result<()> {
    let name = file.file_name().unwrap_or_default().to_string_lossy();
    // A link (from a tarball) would have its target made runnable, as root.
    if !fs::symlink_metadata(file).is_ok_and(|meta| meta.is_file()) {
        return fail(format!("{name} isn't a plain file: nothing was installed."));
    }
    let Some(wanted) = listed(sums, &name) else {
        return fail(format!(
            "SHA256SUMS doesn't list {name}: nothing was installed."
        ));
    };
    if hash(file)? != wanted {
        return fail(format!(
            "{name} doesn't match its SHA256SUMS: it was damaged on the way, or isn't the build it says. Nothing was installed."
        ));
    }
    fs::set_permissions(file, fs::Permissions::from_mode(0o755)).map_err(|source| io(file, source))
}

/// The hash `SHA256SUMS` lists for `name` (`<hash>  <name>`, or `<hash> *<name>`).
fn listed(sums: &str, name: &str) -> Option<String> {
    sums.lines().find_map(|line| {
        let (hash, file) = line.split_once(' ')?;
        (file.trim_start_matches([' ', '*']) == name && hash.len() == 64)
            .then(|| hash.to_ascii_lowercase())
    })
}

/// A file's SHA-256.
pub fn hash(file: &Path) -> Result<String> {
    let out = run("sha256sum", &[&file.to_string_lossy()])?;
    let hash = out.trim_start_matches('\\').split(' ').next();
    Ok(hash.unwrap_or_default().to_owned())
}

/// What build an `ainkrad-core` is, from its own `--version`.
pub fn build(core: &Path) -> Result<String> {
    let said = run(&core.to_string_lossy(), &["--version"])?;
    said.strip_prefix("ainkrad-core ")
        .map(str::to_owned)
        .ok_or_else(|| Error::Cli("it didn't say its version".into()))
}

/// Puts a checked binary in place in one rename: whoever runs the old one keeps it.
pub fn put(from: &Path, to: &str) -> Result<()> {
    let file = fs::File::open(from).map_err(|source| io(from, source))?;
    replace(to, file, 0o755, None).map_err(|source| io(to, source))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_link_is_not_a_binary() {
        let root = tempfile::tempdir().unwrap();
        let target = root.path().join("target");
        fs::write(&target, "x").unwrap();
        let link = root.path().join("ainkrad-core");
        std::os::unix::fs::symlink(&target, &link).unwrap();
        let error = check(&link, "").unwrap_err().to_string();
        assert!(error.contains("isn't a plain file"), "{error}");
        assert_eq!(
            fs::metadata(&target).unwrap().permissions().mode() & 0o111,
            0
        );
    }

    #[test]
    fn a_sum_is_found_by_the_whole_name() {
        let (a, b) = ("a".repeat(64), "B".repeat(64));
        let sums = format!("{a}  ainkrad-core.old\n{b} *ainkrad-core\nshort  ainkrad\n");
        assert_eq!(listed(&sums, "ainkrad-core"), Some("b".repeat(64)));
        assert_eq!(listed(&sums, "ainkrad"), None);
    }

    /// A folder with a fake Core and its sums; `sha256sum` is coreutils', so Linux only.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_changed_binary_is_refused_and_leaves_nothing() {
        let root = tempfile::tempdir().unwrap();
        let (from, parent) = (root.path().join("from"), root.path().join("opt"));
        fs::create_dir(&from).unwrap();
        fs::create_dir(&parent).unwrap();
        let core = from.join("ainkrad-core");
        fs::write(&core, "#!/bin/sh\necho 'ainkrad-core 1.2.3 (abc)'\n").unwrap();
        let refused = |why: &str| {
            let error = take(&from, &parent).err().unwrap().to_string();
            assert!(error.contains(why), "{error}");
            assert_eq!(fs::read_dir(&parent).unwrap().count(), 0);
        };
        refused("has no SHA256SUMS");
        fs::write(from.join("SHA256SUMS"), "").unwrap();
        refused("doesn't list ainkrad-core");
        let sums = format!("{}  ainkrad-core\n", hash(&core).unwrap());
        fs::write(from.join("SHA256SUMS"), sums).unwrap();
        let offer = take(&from, &parent).unwrap();
        assert_eq!(offer.build, "1.2.3 (abc)");
        drop(offer);
        fs::write(&core, "#!/bin/sh\necho 'ainkrad-core 6.6.6'\n").unwrap();
        refused("doesn't match its SHA256SUMS");
    }
}
