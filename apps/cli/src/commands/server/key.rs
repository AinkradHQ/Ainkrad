//! Core's `APP_KEY`: made once, or brought over from another Core. It is read from a file or
//! stdin, never from the command line (where `ps` shows it), and never printed.

use std::io::{IsTerminal, Read};
use std::path::Path;

use ainkrad_runner::Result;
use base64::Engine;
use base64::engine::general_purpose::STANDARD;

use super::files::{ENV, HOME, UNIT, setting, with_setting};
use super::system::{KeyCheck, active, fail, io, key_check, owner, read, ready, run, write};
use crate::terminal::read_secret;

/// A fresh key, from the system's random source.
pub fn generate() -> Result<String> {
    let mut bytes = [0u8; 32];
    std::fs::File::open("/dev/urandom")
        .and_then(|mut random| random.read_exact(&mut bytes))
        .map_err(|source| io("/dev/urandom", source))?;
    Ok(format!("base64:{}", STANDARD.encode(bytes)))
}

/// Reads a key from `source`: a file, or `-` for stdin.
pub fn read_from(source: &Path) -> Result<String> {
    let text = if source == Path::new("-") {
        if std::io::stdin().is_terminal() {
            read_secret("Paste the other Core's APP_KEY, then press Enter: ")?
        } else {
            let mut text = String::new();
            std::io::stdin()
                .read_to_string(&mut text)
                .map_err(|error| io("stdin", error))?;
            text
        }
    } else {
        std::fs::read_to_string(source).map_err(|error| io(source, error))?
    };
    match parse(&text) {
        Some(key) => Ok(key),
        None => fail(
            "That holds no APP_KEY: give the key itself (base64:…, 32 bytes), its APP_KEY= line, or the other Core's .env.",
        ),
    }
}

/// The key in `text`: alone, as an `APP_KEY=` line, or in a whole `.env`.
fn parse(text: &str) -> Option<String> {
    let key = setting(text, "APP_KEY").unwrap_or_else(|| text.trim().to_owned());
    let bytes = STANDARD.decode(key.strip_prefix("base64:")?).ok()?;
    (bytes.len() == 32).then_some(key)
}

/// `env` with `key` as Core's key. The one it had still opens what it encrypted.
fn with_key(env: &str, key: &str) -> String {
    let old = setting(env, "APP_KEY");
    let previous = setting(env, "APP_PREVIOUS_KEYS").unwrap_or_default();
    let mut keys: Vec<&str> = old.iter().map(String::as_str).collect();
    keys.extend(previous.split(',').map(str::trim));
    keys.retain(|old| !old.is_empty() && *old != key);
    let env = with_setting(env, "APP_KEY", key);
    if keys.is_empty() {
        return env;
    }
    with_setting(&env, "APP_PREVIOUS_KEYS", &keys.join(","))
}

/// `ainkrad core key:import <file|->`: takes the key of the Core a restored database came from,
/// and keeps it only if everything opens.
pub fn import(source: &Path) -> Result<()> {
    ready("key:import")?;
    let Some(env) = read(ENV)? else {
        return fail(format!(
            "There's no Core in {HOME}. Install it with that key: sudo ainkrad core install --key-file <file>"
        ));
    };
    let key = read_from(source)?;
    if setting(&env, "APP_KEY").as_deref() == Some(&key) {
        println!("Core has this key already.");
        println!("{}", key_check()?);
        return Ok(());
    }
    let owner = Some(owner()?);
    // Whether its own key already opened everything: then this one wasn't needed for that.
    let needed = key_check().is_err();
    write(ENV, &with_key(&env, &key), 0o600, owner)?;
    match key_check() {
        Ok(said) => println!("{said}"),
        Err(why) => {
            write(ENV, &env, 0o600, owner)?;
            let KeyCheck::Locked(error) = why else {
                return Err(why.into());
            };
            return fail(format!(
                "With that key: {error} Core keeps the key it had; nothing was changed."
            ));
        }
    }
    if !needed {
        println!(
            "Note: everything stored already opened with Core's own key, so this key wasn't needed to open anything. It is Core's key now all the same."
        );
    }
    if active(UNIT) {
        run("systemctl", &["restart", UNIT])?;
    }
    println!("Core uses this key now, and still opens what its earlier key encrypted.");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const A: &str = "base64:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=";

    #[test]
    fn a_key_is_read_alone_or_from_an_env_file() {
        assert_eq!(parse(A).as_deref(), Some(A));
        assert_eq!(parse(&format!("{A}\n")).as_deref(), Some(A));
        let env = format!("# x\nAPP_ENV=local\nAPP_KEY=\"{A}\"\nPORT=1\n");
        assert_eq!(parse(&env).as_deref(), Some(A));
        for bad in ["", "hunter2", "base64:c2hvcnQ=", "APP_KEY=\n", "base64:%%%"] {
            assert_eq!(parse(bad), None, "{bad}");
        }
        let made = generate().unwrap();
        assert_eq!(parse(&made).as_deref(), Some(made.as_str()));
        assert_ne!(made, generate().unwrap());
    }

    #[test]
    fn the_key_before_still_opens_what_it_encrypted() {
        let one = with_key("APP_KEY=old\nX=1\n", "new");
        assert_eq!(setting(&one, "APP_KEY").unwrap(), "new");
        assert_eq!(setting(&one, "APP_PREVIOUS_KEYS").unwrap(), "old");
        // Back again: each key is listed once, and the current one isn't.
        let two = with_key(&one, "old");
        assert_eq!(setting(&two, "APP_KEY").unwrap(), "old");
        assert_eq!(setting(&two, "APP_PREVIOUS_KEYS").unwrap(), "new");
        assert_eq!(setting(&two, "X").unwrap(), "1");
    }
}
