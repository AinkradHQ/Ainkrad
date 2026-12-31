//! Postgres and Caddy on a server, for `ainkrad core install`.

use std::path::Path;
use std::time::Duration;

use ainkrad_runner::Result;

use super::files::{CADDYFILE, SITE, USER, site, with_import, without_import};
use super::system::{Steps, active, apt, fail, io, read, remove, run, sql, works, write};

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

/// pgvector in Core's database, which the Brain searches by meaning with; says whether it was
/// added now. Only Postgres's superuser can add it, so Core can't itself. Core works without it
/// (the Brain then searches by words only), so failing here never fails the install.
pub fn vectors(steps: &Steps) -> Result<bool> {
    let found = |query: &str| sql(USER, query).is_ok_and(|found| found == "1");
    if found("SELECT 1 FROM pg_extension WHERE extname = 'vector'") {
        steps.fine("pgvector, for the Brain's search by meaning");
        return Ok(false);
    }
    let mut failed = None;
    steps.step(
        "add pgvector to the database, for the Brain's search by meaning",
        || {
            let add = || {
                if !found("SELECT 1 FROM pg_available_extensions WHERE name = 'vector'") {
                    let version: u32 = sql("postgres", "SHOW server_version_num")?
                        .parse()
                        .unwrap_or_default();
                    let package = format!("postgresql-{}-pgvector", version / 10_000);
                    apt(&[package.as_str()])?;
                }
                sql(USER, "CREATE EXTENSION IF NOT EXISTS vector").map(drop)
            };
            failed = add().err();
            Ok(())
        },
    )?;
    if let Some(error) = &failed {
        println!(
            "  •  pgvector couldn't be added: {error}\n     Core works without it: the Brain searches by words only. To try again: sudo ainkrad core install"
        );
    }
    Ok(failed.is_none() && !steps.dry)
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

/// The rule that lets the web in: its own, marked, so `uninstall` finds it again.
const OPEN: [&str; 10] = [
    "-p",
    "tcp",
    "-m",
    "multiport",
    "--dports",
    "80,443",
    "-m",
    "comment",
    "--comment",
    "ainkrad",
];

/// Ports 80 and 443 open in this server's own firewall. Some clouds' images (Oracle's) reject
/// whatever iptables doesn't let in; ufw, when it is on, gets the same. The provider's firewall
/// (a security list or group) is out of reach from here.
pub fn firewall(steps: &Steps) -> Result<()> {
    let Ok(rules) = run("iptables", &["-S", "INPUT"]) else {
        return Ok(());
    };
    let ufw = run("ufw", &["status"]).is_ok_and(|s| s.starts_with("Status: active"));
    let Some(at) = blocked_at(&rules) else {
        if ufw {
            steps.step("let the web in through ufw (ports 80 and 443)", || {
                run("ufw", &["allow", "80,443/tcp"]).map(drop)
            })?;
        }
        return Ok(());
    };
    steps.step("open ports 80 and 443 in this server's firewall", || {
        let at = at.to_string();
        let mut args = vec!["-I", "INPUT", &at];
        args.extend(OPEN);
        args.extend(["-j", "ACCEPT"]);
        run("iptables", &args)?;
        keep_rules()
    })
}

/// Takes the rule `firewall` added back out.
pub fn firewall_out(steps: &Steps) -> Result<()> {
    if !run("iptables", &["-S", "INPUT"]).is_ok_and(|rules| rules.contains("--comment ainkrad")) {
        return Ok(());
    }
    steps.step(
        "close the ports Core opened in this server's firewall",
        || {
            let mut args = vec!["-D", "INPUT"];
            args.extend(OPEN);
            args.extend(["-j", "ACCEPT"]);
            run("iptables", &args)?;
            keep_rules()
        },
    )
}

/// Saved, so a reboot keeps them, when the server saves its rules (iptables-persistent).
fn keep_rules() -> Result<()> {
    if works("netfilter-persistent", &["--help"]) {
        run("netfilter-persistent", &["save"])?;
    }
    Ok(())
}

/// Where to put the rule that lets the web in: before the first rule that rejects or drops, or
/// first when the policy drops. None when nothing blocks, or 443 is already let in.
fn blocked_at(rules: &str) -> Option<usize> {
    let added: Vec<&str> = rules.lines().filter(|l| l.starts_with("-A ")).collect();
    let lets_in = |l: &&str| {
        l.contains("-j ACCEPT")
            && (l.contains("--dport 443") || l.contains("443") && l.contains("--dports"))
    };
    if added.iter().any(lets_in) {
        return None;
    }
    let blocks = |l: &&str| l.contains("-j REJECT") || l.contains("-j DROP");
    match added.iter().position(blocks) {
        Some(index) => Some(index + 1),
        None => rules.lines().any(|l| l == "-P INPUT DROP").then_some(1),
    }
}

#[cfg(test)]
mod tests {
    use super::blocked_at;

    const ORACLE: &str = "-P INPUT ACCEPT
-A INPUT -m state --state RELATED,ESTABLISHED -j ACCEPT
-A INPUT -p icmp -j ACCEPT
-A INPUT -i lo -j ACCEPT
-A INPUT -p tcp -m state --state NEW -m tcp --dport 22 -j ACCEPT
-A INPUT -j REJECT --reject-with icmp-host-prohibited";

    #[test]
    fn the_web_goes_in_before_the_reject() {
        assert_eq!(blocked_at(ORACLE), Some(5));
    }

    #[test]
    fn nothing_to_open_when_open_or_unblocked() {
        let open = ORACLE.replace(
            "--dport 22",
            "--dport 22 -j ACCEPT\n-A INPUT -p tcp -m tcp --dport 443",
        );
        assert_eq!(blocked_at(&open), None);
        let ours = format!(
            "{ORACLE}\n-A INPUT -p tcp -m multiport --dports 80,443 -m comment --comment ainkrad -j ACCEPT"
        );
        assert_eq!(blocked_at(&ours), None);
        assert_eq!(blocked_at("-P INPUT ACCEPT"), None);
        assert_eq!(blocked_at("-P INPUT DROP"), Some(1));
    }
}
