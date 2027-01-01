//! `ainkrad core restore` on Core's server.

use std::fs;
use std::path::Path;

use ainkrad_runner::Result;

use super::answers;
use super::files::{BACKUPS, BIN, CLI, HOME, UNIT};
use super::release::build;
use super::services::vectors;
use super::system::{Steps, active, core, create, fail, io, owner, run};

/// `sudo ainkrad core restore <file> [--yes]`: Core's own restore, with Core stopped for it and
/// started again whatever came of it. The file is copied to where Core's user can read it.
/// pgvector is put back after it: Core's own role can't.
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
    // Both results first, so a Core that doesn't come up never hides how the restore went.
    let restored = match status {
        // The restore dropped everything in the database, pgvector with it.
        Ok(status) if status.success() => vectors(&Steps::new(false)).map(drop),
        Ok(_) => fail("The restore didn't finish; the lines above say why."),
        Err(source) => Err(io(CLI, source)),
    };
    let started = if was_running {
        run("systemctl", &["start", UNIT])
            .and_then(|_| answers(&build(Path::new(BIN))?))
            .map(|_| println!("Core is running again."))
    } else {
        Ok(())
    };
    match (restored, started) {
        (Ok(()), started) => started,
        (restored, Ok(())) => restored,
        (Err(restored), Err(started)) => fail(format!(
            "{restored}\nCore didn't come up again either: {started}"
        )),
    }
}
