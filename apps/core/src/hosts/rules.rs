//! What a host must be before it is saved, beyond each field's own rules: ssh values, unique
//! names, a short jump chain without loops, and that what it names exists.

use std::collections::HashMap;

use ainkrad_protocol::api::MAX_JUMPS;
use laravel::validation::InvalidInput;

use super::{Draft, passwords, ssh};
use crate::models::{AuthKind, Host, Project, SshKey};

/// Checks what field rules can't: ssh values, unique names, and that what it names exists.
/// `at(i)` is the path prefix of draft `i`; `me` the host being edited.
pub async fn validate(
    drafts: &[Draft],
    at: impl Fn(usize) -> String,
    me: Option<&str>,
) -> laravel::Result<()> {
    let mut errors = InvalidInput::new();
    let all = Host::query().get().await?;
    let others: Vec<(String, String)> = (all.iter())
        .filter(|h| Some(h.id.as_str()) != me)
        .map(|h| (h.name.clone(), h.id.clone()))
        .collect();
    let named = |name: &str| others.iter().any(|(n, _)| n.eq_ignore_ascii_case(name));
    let links = links(&all, drafts, me);
    for (i, draft) in drafts.iter().enumerate() {
        let p = at(i);
        let mut fail = |field: &str, message: String| {
            errors.add(format!("{p}{field}"), message);
        };
        let twice = drafts[..i]
            .iter()
            .any(|d| d.name.eq_ignore_ascii_case(&draft.name));
        if draft.name.is_empty() {
            fail("name", "Give the host a name.".into());
        } else if named(&draft.name) || twice {
            fail("name", format!("Another host is called {}.", draft.name));
        }
        if let Err(why) = ssh::hostname(&draft.hostname) {
            fail("hostname", why.into());
        }
        if let Some(Err(why)) = draft.user.as_deref().map(ssh::user) {
            fail("user", why.into());
        }
        if draft.port == 0 {
            fail("port", "A port is a number from 1 to 65535.".into());
        }
        for (key, why) in ssh::options(&draft.options) {
            fail(&format!("options.{key}"), why);
        }
        for (j, forward) in draft.forwards.iter().enumerate() {
            if let Err(why) = ssh::hostname(&forward.remote_host) {
                fail(&format!("forwards.{j}.remote_host"), why.into());
            }
            if draft.forwards[..j]
                .iter()
                .any(|f| f.local_port == forward.local_port)
            {
                let why = "Each forward needs its own local port.";
                fail(&format!("forwards.{j}.local_port"), why.into());
            }
        }
        match (&draft.auth, &draft.key_id) {
            (AuthKind::Key, None) => fail("auth.key_id", "Pick a key.".into()),
            (AuthKind::Key, Some(id))
                if !SshKey::query().filter(SshKey::id.eq(id)).exists().await? =>
            {
                fail("auth.key_id", "Pick a key that still exists.".into());
            }
            _ => {}
        }
        if let Some(id) = &draft.jump_host_id
            && (Some(id.as_str()) == me || !others.iter().any(|(_, o)| o == id))
        {
            fail("jump_host_id", "Pick another host to jump through.".into());
        }
        if let Some(name) = &draft.jump_host {
            let in_batch = (drafts.iter())
                .any(|d| d.name.eq_ignore_ascii_case(name) && !std::ptr::eq(d, draft));
            if !in_batch && !named(name) {
                fail("jump_host", format!("No host is called {name}."));
            }
        }
        // An edit can lengthen the chains of the hosts that jump through it: check them all.
        let starts: Vec<String> = match me {
            Some(_) => links.keys().cloned().collect(),
            None => vec![draft.name.to_lowercase()],
        };
        if let Some(why) = starts.iter().find_map(|start| chain_problem(&links, start)) {
            let field = if draft.jump_host.is_some() {
                "jump_host"
            } else {
                "jump_host_id"
            };
            fail(field, why);
        }
        if matches!(draft.password, Some(Some(_))) && draft.auth != AuthKind::Password {
            let why = "A password is kept only for a host that signs in with one.";
            fail("password", why.into());
        }
        let keeps = match (&draft.password, me) {
            (Some(password), _) => password.is_some(),
            (None, Some(me)) => !passwords::stored(&[me.to_owned()]).await?.is_empty(),
            (None, None) => false,
        };
        let jumps = draft.jump_host_id.is_some() || draft.jump_host.is_some();
        if keeps && jumps && draft.auth == AuthKind::Password {
            let why = "A stored password works only without a jump host: its ssh would be offered it too.";
            fail("password", why.into());
        }
        let live = Project::query()
            .filter(Project::id.is_in(&draft.projects) & Project::deleted_at.is_null())
            .count()
            .await?;
        if live != draft.projects.len() as u64 {
            fail("projects", "Pick projects that still exist.".into());
        }
    }
    if errors.is_empty() {
        Ok(())
    } else {
        Err(errors.into())
    }
}

/// Each host's jump host, by lowercase name, as they would be after the drafts are saved.
fn links(all: &[Host], drafts: &[Draft], me: Option<&str>) -> HashMap<String, Option<String>> {
    // The host being edited goes by its new name.
    let name_of = |id: &str| match (me, drafts.first()) {
        (Some(me), Some(draft)) if me == id => Some(draft.name.to_lowercase()),
        _ => (all.iter().find(|h| h.id == id)).map(|h| h.name.to_lowercase()),
    };
    let mut links: HashMap<String, Option<String>> = (all.iter())
        .filter(|h| Some(h.id.as_str()) != me)
        .map(|h| {
            (
                h.name.to_lowercase(),
                h.jump_host_id.as_deref().and_then(name_of),
            )
        })
        .collect();
    for draft in drafts {
        let jump = (draft.jump_host.as_ref().map(|n| n.to_lowercase()))
            .or_else(|| draft.jump_host_id.as_deref().and_then(name_of));
        links.insert(draft.name.to_lowercase(), jump);
    }
    links
}

/// Why the chain of jump hosts from `start` can't be used: it loops, or is too long.
fn chain_problem(links: &HashMap<String, Option<String>>, start: &str) -> Option<String> {
    let mut seen = vec![start];
    let mut at = start;
    while let Some(Some(next)) = links.get(at) {
        if seen.contains(&next.as_str()) {
            return Some("These jump hosts go round in a loop: pick another.".into());
        }
        if seen.len() > MAX_JUMPS {
            return Some(format!(
                "A host is at most {MAX_JUMPS} jumps away: pick a nearer jump host."
            ));
        }
        seen.push(next);
        at = next;
    }
    None
}
