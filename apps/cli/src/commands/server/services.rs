//! Postgres and Caddy on a server, for `ainkrad core install`.

use std::path::Path;
use std::time::Duration;

use ainkrad_runner::Result;

use super::files::{CADDYFILE, SITE, USER, site, with_import, without_import};
use super::system::{Steps, active, fail, io, read, remove, run, sql, works, write};

/// The packages Core needs that aren't here.
pub fn missing_packages() -> Vec<&'static str> {
    let cluster = || run("pg_lsclusters", &["-h"]).is_ok_and(|list| !list.is_empty());
    let mut missing = Vec::new();
    if !cluster() {
        missing.push("postgresql");
    }
    if !Path::new("/usr/bin/caddy").exists() {
        missing.push("caddy");
    }
    if !Path::new("/etc/ssl/certs/ca-certificates.crt").exists() {
        missing.push("ca-certificates");
    }
    missing
}

/// Postgres running, new enough, with Core's role and a database that role owns.
pub fn postgres(steps: &Steps) -> Result<()> {
    if !active("postgresql.service") || !works("pg_isready", &["-q"]) {
        steps.step("start Postgres, now and at every boot", || {
            run("systemctl", &["enable", "--now", "postgresql.service"])?;
            for _ in 0..60 {
                if works("pg_isready", &["-q"]) {
                    return Ok(());
                }
                std::thread::sleep(Duration::from_millis(500));
            }
            fail("Postgres didn't come up in 30 s. See: pg_lsclusters, journalctl -u 'postgresql*'")
        })?;
    }
    // In a dry run it may not be installed yet: everything below is then still to do.
    let version = sql("postgres", "SHOW server_version_num");
    let version: u32 = match version {
        Ok(version) => version.parse().unwrap_or_default(),
        Err(_) if steps.dry => 0,
        Err(error) => return Err(error),
    };
    if version != 0 && version < 170_000 {
        return fail(format!(
            "This server has PostgreSQL {}, and Core needs 17 or newer. Upgrade it (or use a newer Ubuntu), then run this again.",
            version / 10_000
        ));
    }
    let there =
        |query: &str| version != 0 && sql("postgres", query).is_ok_and(|found| found == "1");
    if there(&format!("SELECT 1 FROM pg_roles WHERE rolname = '{USER}'")) {
        steps.fine(&format!("the database role {USER}"));
    } else {
        steps.step(&format!("make the database role {USER} (no password: only this server's {USER} user is let in)"), || {
            sql("postgres", &format!("CREATE ROLE {USER} LOGIN")).map(drop)
        })?;
    }
    if database_exists() {
        return adopt(steps);
    }
    steps.step(&format!("make the database {USER}, owned by {USER}"), || {
        // The same order for names everywhere, whatever the server's language.
        sql(
            "postgres",
            &format!(
                "CREATE DATABASE {USER} OWNER {USER} TEMPLATE template0 ENCODING 'UTF8' LOCALE 'C.UTF-8' LOCALE_PROVIDER icu ICU_LOCALE 'en-US'"
            ),
        )
        .map(drop)
    })
}

pub fn database_exists() -> bool {
    sql(
        "postgres",
        &format!("SELECT 1 FROM pg_database WHERE datname = '{USER}'"),
    )
    .is_ok_and(|found| found == "1")
}

/// How many migrations the database has had; `None` when it has no Core in it.
pub fn migrations() -> Option<u32> {
    sql(USER, "SELECT count(*) FROM migrations")
        .ok()?
        .parse()
        .ok()
}

/// A database that is there already, perhaps restored by Postgres's superuser: Core's role must
/// own it and its tables, to migrate and to restore.
fn adopt(steps: &Steps) -> Result<()> {
    let others = format!(
        "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE {THEIRS} AND pg_get_userbyid(c.relowner) <> '{USER}'"
    );
    let owned = sql(
        "postgres",
        &format!("SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = '{USER}'"),
    )? == USER;
    if owned && sql(USER, &others)? == "0" {
        steps.fine(&format!("the database {USER}, kept as it is"));
        return Ok(());
    }
    steps.step(&format!("give the database {USER} and its tables to the role {USER}"), || {
        sql("postgres", &format!("ALTER DATABASE {USER} OWNER TO {USER}"))?;
        let give = format!(
            "DO $$ DECLARE t regclass; BEGIN
               FOR t IN SELECT c.oid FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE {THEIRS}
               LOOP EXECUTE format('ALTER TABLE %s OWNER TO {USER}', t); END LOOP; END $$"
        );
        sql(USER, &give).map(drop)
    })
}

/// Core's tables, views and own sequences (one behind a column follows its table).
const THEIRS: &str = "n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm', 'S')
    AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype IN ('a', 'e', 'i'))";

/// Core's site in Caddy: its own file, and one line in the Caddyfile that brings it in. Nothing
/// else there changes, and a config Caddy refuses is taken back.
pub fn caddy(steps: &Steps, domain: &str, internal: bool) -> Result<()> {
    let wanted = site(domain, internal);
    let (old_site, old_file) = (read(SITE)?, read(CADDYFILE)?);
    let caddyfile = with_import(old_file.as_deref().unwrap_or_default());
    let same = old_site.as_deref() == Some(&wanted) && old_file.as_deref() == Some(&caddyfile);
    if same && active("caddy.service") {
        steps.fine(&format!("Caddy serves https://{domain}"));
        return Ok(());
    }
    steps.step(&format!("serve https://{domain} from Caddy ({SITE}, and one import line in {CADDYFILE})"), || {
        write(SITE, &wanted, 0o644, None)?;
        write(CADDYFILE, &caddyfile, 0o644, None)?;
        // Both files as they were, and Caddy told so.
        let undo = || -> Result<()> {
            put_back(SITE, old_site.as_deref())?;
            put_back(CADDYFILE, old_file.as_deref())
        };
        if let Err(error) = run("caddy", &["validate", "--adapter", "caddyfile", "--config", CADDYFILE]) {
            undo()?;
            return fail(format!(
                "Caddy refuses the config with Core's site in it, so it was put back as it was: {error}. If {domain} is in {CADDYFILE} already, take it out there, then run this again."
            ));
        }
        run("systemctl", &["enable", "caddy.service"])?;
        if let Err(error) = run("systemctl", &["reload-or-restart", "caddy.service"]) {
            undo()?;
            let _ = run("systemctl", &["reload-or-restart", "caddy.service"]);
            return fail(format!(
                "Caddy didn't start with Core's site, so it was put back as it was: {error}. Something else may hold port 443 (sudo ss -ltnp 'sport = :443'); see journalctl -u caddy."
            ));
        }
        if internal {
            // Its authority, trusted on this server, so the last check can reach Core.
            run("caddy", &["trust"])?;
        }
        Ok(())
    })
}

/// Takes Core's site out of Caddy.
pub fn caddy_out(steps: &Steps) -> Result<()> {
    let caddyfile = read(CADDYFILE)?.unwrap_or_default();
    let without = without_import(&caddyfile);
    if without == caddyfile && read(SITE)?.is_none() {
        return Ok(());
    }
    steps.step("take Core's site out of Caddy", || {
        if without != caddyfile {
            write(CADDYFILE, &without, 0o644, None)?;
        }
        remove(SITE).map_err(|source| io(SITE, source))?;
        if active("caddy.service") {
            run("systemctl", &["reload", "caddy.service"])?;
        }
        Ok(())
    })
}

fn put_back(path: &str, text: Option<&str>) -> Result<()> {
    match text {
        Some(text) => write(path, text, 0o644, None),
        None => remove(path).map_err(|source| io(path, source)),
    }
}
