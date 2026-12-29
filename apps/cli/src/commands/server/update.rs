//! `ainkrad core update` on Core's server.

use std::path::Path;

use ainkrad_runner::Result;

use super::files::{BIN, PREVIOUS, UNIT};
use super::release::{build, hash, put, take};
use super::services::vectors;
use super::system::{Steps, core_says, fail, io, ready, remove, run};
use super::{answers, backup, command, installed, migrations, shown, unpack_in};
use super::{machine_here, updater};

/// `sudo ainkrad core update --from <folder or tarball>`: backup, swap, migrate, restart, check.
/// If the new Core doesn't come up, the one before is put back.
pub fn update(from: &Path, dry: bool) -> Result<()> {
    ready("update")?;
    update_with(from, &Steps::new(dry))
}

/// [`update`] with these steps (`--latest` reports each one to Core).
pub fn update_with(from: &Path, steps: &Steps) -> Result<()> {
    let dry = steps.dry;
    let old = Path::new(BIN);
    if !installed() || !old.exists() {
        return fail(
            "Core isn't installed on this server. Install it: sudo ainkrad core install --domain <name> --from …",
        );
    }
    let offer = take(from, unpack_in(dry))?;
    let before = build(old).unwrap_or_else(|_| "(one that doesn't run)".into());
    if hash(&offer.core)? == hash(old)? {
        command(steps, &offer)?;
        services_here(steps)?;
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
    command(steps, &offer)?;
    services_here(steps)?;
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

/// The server's own machine, Core's update service and pgvector after an update: set up if this
/// install predates them, the machine moved to the new `ainkrad`. A new setting in Core's `.env`
/// needs Core restarted to be read, and so does pgvector to be used at once.
fn services_here(steps: &Steps) -> Result<()> {
    // All, always: an older install gains whichever it lacks.
    if machine_here::update(steps)? | updater::set_up(steps)? | vectors(steps)? {
        steps.step("restart Core to read what is new", || {
            run("systemctl", &["restart", UNIT]).map(drop)
        })?;
    }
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
