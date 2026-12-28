//! `ainkrad core uninstall`: the service and binaries go; the data goes only with `--purge`.

use std::fs;
use std::io::{BufRead, Write};
use std::path::Path;

use ainkrad_runner::Result;

use super::files::{CLI, HOME, OPT, UNIT, UNIT_FILE, USER};
use super::services::{caddy_out, database_exists, firewall_out};
use super::system::{Steps, fail, io, ready, remove, run, sql, works};
use super::{machine_here, updater};

/// `sudo ainkrad core uninstall [--purge]`.
pub fn uninstall(purge: bool) -> Result<()> {
    ready("uninstall")?;
    if purge {
        println!(
            "This deletes everything Core holds here: its database, its backups and its key ({HOME}). Nothing brings them back."
        );
        print!("Type delete everything to go on: ");
        let _ = std::io::stdout().flush();
        let mut answer = String::new();
        let _ = std::io::stdin().lock().read_line(&mut answer);
        if answer.trim() != "delete everything" {
            return fail("Nothing was changed.");
        }
    }
    let steps = Steps::new(false);
    if Path::new(UNIT_FILE).exists() {
        steps.step("stop Core and remove its service", || {
            run("systemctl", &["disable", "--now", UNIT])?;
            remove(UNIT_FILE).map_err(|source| io(UNIT_FILE, source))?;
            run("systemctl", &["daemon-reload"]).map(drop)
        })?;
    }
    machine_here::remove_all(&steps, purge)?;
    updater::remove_all(&steps)?;
    caddy_out(&steps)?;
    firewall_out(&steps)?;
    if Path::new(OPT).exists() {
        steps.step(&format!("remove {OPT}"), || {
            fs::remove_dir_all(OPT).map_err(|source| io(OPT, source))
        })?;
    }
    if !purge {
        println!(
            "Core is gone from this server. Kept: its database `{USER}`, and {HOME} (its key and backups)."
        );
        println!(
            "Install it again and it goes on with them. To delete them: sudo ainkrad core uninstall --purge"
        );
        return Ok(());
    }
    if database_exists() {
        steps.step("delete the database", || {
            sql("postgres", &format!("DROP DATABASE {USER} WITH (FORCE)")).map(drop)
        })?;
    }
    steps.step("delete the database role", || {
        sql("postgres", &format!("DROP ROLE IF EXISTS {USER}")).map(drop)
    })?;
    if Path::new(HOME).exists() {
        steps.step(&format!("delete {HOME}"), || {
            fs::remove_dir_all(HOME).map_err(|source| io(HOME, source))
        })?;
    }
    if works("id", &[USER]) {
        run("userdel", &[USER])?;
    }
    println!("Core and all of its data are gone. Postgres, Caddy and {CLI} stay.");
    Ok(())
}
