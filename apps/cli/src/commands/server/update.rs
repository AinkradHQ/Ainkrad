//! `ainkrad core update` and `ainkrad core restore` on Core's server.

use std::fs;
use std::path::Path;

use ainkrad_runner::Result;

use super::files::{BACKUPS, BIN, CLI, HOME, PREVIOUS, UNIT};
use super::release::{build, hash, put, take};
use super::system::{Steps, active, core, core_says, create, fail, io, owner, ready, remove, run};
use super::{answers, backup, command, installed, migrations, shown, unpack_in};

/// `sudo ainkrad core update --from <folder or tarball>`: backup, swap, migrate, restart, check.
/// If the new Core doesn't come up, the one before is put back.
pub fn update(from: &Path, dry: bool) -> Result<()> {
    ready("update")?;
    let old = Path::new(BIN);
    if !installed() || !old.exists() {
        return fail(
            "Core isn't installed on this server. Install it: sudo ainkrad core install --domain <name> --from …",
        );
    }
    let steps = Steps { dry };
    let offer = take(from, unpack_in(dry))?;
    let before = build(old).unwrap_or_else(|_| "(one that doesn't run)".into());
    if hash(&offer.core)? == hash(old)? {
        command(&steps, &offer)?;
        println!("Core is {before} already.");
        return Ok(());
    }
    println!("Core {before} → {}:", offer.build);
    let mut saved = String::new();
    steps.step("back up the database", || {
        saved = backup()?;
        println!("     {saved}");
        Ok(())
    })?;
    let had = migrations();
    if !dry {
        // One from an earlier update must never be what a failure puts back.
        remove(PREVIOUS).map_err(|source| io(PREVIOUS, source))?;
    }
    let swapped = (|| {
        steps.step("stop Core and put the new one in place", || {
            run("systemctl", &["stop", UNIT])?;
            put(old, PREVIOUS)?;
            put(&offer.core, BIN)
        })?;
        steps.step("bring the database up to date", || {
            core_says(&["migrate", "--force"]).map(drop)
        })?;
        steps.step("start Core and check that it answers", || {
            run("systemctl", &["start", UNIT])?;
            answers(&offer.build).map(drop)
        })
    })();
    if let Err(error) = swapped {
        return Err(put_back(&error.to_string(), &before, had, &saved));
    }
    command(&steps, &offer)?;
    if dry {
        println!("Nothing was changed. Run it without --dry-run to do this.");
        return Ok(());
    }
    println!(
        "Core is {} now. The backup from before: {saved}",
        offer.build
    );
    Ok(())
}

/// Puts the binary from before back and says exactly how far that goes: a migration that ran
/// stays, and only the backup undoes it.
fn put_back(error: &str, before: &str, had: Option<u32>, saved: &str) -> ainkrad_runner::Error {
    println!("  •  that failed: put Core {before} back");
    // The swap itself may be what failed: then the old one is still in place.
    let back = (|| {
        run("systemctl", &["stop", UNIT])?;
        if Path::new(PREVIOUS).exists() {
            put(Path::new(PREVIOUS), BIN)?;
        }
        run("systemctl", &["start", UNIT])?;
        answers(&build(Path::new(BIN))?)
    })();
    let mut said = format!("The update failed: {error}\n");
    said += &match back {
        Ok(health) => format!("Core {} is back and answers.", shown(&health)),
        Err(error) => format!("Core {before} was put back too, but didn't come up: {error}"),
    };
    said += &match (had, migrations()) {
        (Some(had), Some(has)) if has == had => {
            "\nThe database is as it was: no migration had run.".to_owned()
        }
        (had, has) => {
            let ran = match (had, has) {
                (Some(had), Some(has)) => {
                    format!("{} of the new version's migrations", has.abs_diff(had))
                }
                _ => "Some of the new version's migrations may".to_owned(),
            };
            let verb = if had.is_some() && has.is_some() {
                "had already run"
            } else {
                "have run"
            };
            format!(
                "\nThis isn't a full rollback: {ran} {verb}, so the older Core is on a newer database. To take the database back too, losing what changed since the update began:\n  sudo ainkrad core restore {saved}"
            )
        }
    };
    ainkrad_runner::Error::Cli(said)
}

/// `sudo ainkrad core restore <file> [--yes]`: Core's own restore, with Core stopped for it and
/// started again whatever came of it. The file is copied to where Core's user can read it.
pub fn restore(args: &[String]) -> Result<()> {
    let mut args = args.to_vec();
    let file = args.iter().position(|arg| !arg.starts_with('-'));
    let mut copied = None;
    if let Some(at) = file
        && Path::new(&args[at]).is_file()
        && !Path::new(&args[at]).starts_with(HOME)
    {
        let copy = format!("{BACKUPS}/.restoring.dump");
        let from = fs::File::open(&args[at]).map_err(|source| io(&args[at], source))?;
        create(&copy, from, 0o600, Some(owner()?)).map_err(|source| io(&copy, source))?;
        println!("Restoring {} (Core reads a copy of it).", args[at]);
        args[at].clone_from(&copy);
        copied = Some(copy);
    }
    let was_running = active(UNIT);
    if was_running {
        run("systemctl", &["stop", UNIT])?;
    }
    let status = core(std::iter::once(&"restore".to_owned()).chain(&args)).status();
    if let Some(copy) = copied {
        let _ = fs::remove_file(copy);
    }
    if was_running {
        run("systemctl", &["start", UNIT])?;
        answers(&build(Path::new(BIN))?)?;
        println!("Core is running again.");
    }
    match status {
        Ok(status) if status.success() => Ok(()),
        Ok(_) => fail("The restore didn't finish; the lines above say why."),
        Err(source) => Err(io(CLI, source)),
    }
}
