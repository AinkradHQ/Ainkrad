//! "remember: …" typed in a session: the one way a memory is saved without an app or the CLI.

use ainkrad_protocol::api::{MemoryKind, MemoryVia};

use super::memories::{self, Draft, LONGEST};
use super::pasted;

/// What the person asked to be remembered, when a prompt is nothing but that: "remember: …" or
/// "remember this: …", with "everywhere" after "remember" for every project. A longer prompt,
/// a question, or "remember to …" / "remember that …" is a task for the agent, not a memory.
// ponytail: these English words only, on purpose: a wrong save is worse than a missed one. What
// is said any other way is for the proposals (B3), which read the session with a model.
fn asked(typed: &str) -> Option<(bool, &str)> {
    /// What follows `word` at the start of `text`, whatever its case.
    fn after<'a>(text: &'a str, word: &str) -> Option<&'a str> {
        let head = text.get(..word.len())?;
        head.eq_ignore_ascii_case(word).then(|| &text[word.len()..])
    }
    let text = typed.trim();
    let text = after(text, "please ").unwrap_or(text);
    let rest = after(text, "remember")?;
    let (everywhere, rest) = match after(rest, " everywhere") {
        Some(rest) => (true, rest),
        None => (false, rest),
    };
    let said = after(rest, ":").or_else(|| after(rest, " this:"))?.trim();
    let fits = !said.contains('\n') && said.chars().count() <= LONGEST && !said.ends_with('?');
    (fits && said.split_whitespace().count() >= 2).then_some((everywhere, said))
}

/// `said` as a sentence: a full stop last. Its first letter stays as typed: `main` is not `Main`.
fn sentence(said: &str) -> String {
    match said.ends_with(['.', '!']) {
        true => said.to_owned(),
        false => format!("{said}."),
    }
}

/// Saves what the prompt at `seq` of the session asked to be remembered, if it asked. Only a
/// prompt Core itself sent to the session counts (a machine reports the rows, and what runs on
/// it must not be able to write the person's memories), and of it only the words the person
/// typed, never what they pasted. A failure is logged: the prompt has reached the agent either way.
pub async fn said(session_id: &str, project_id: &str, seq: u64, text: &str) {
    let saved = async {
        // ponytail: a sent prompt counts every time a machine reports it, so one can bring back a
        // rule the person deleted or reworded since, in their own old words. Use each sent prompt
        // once (a mark on its `brain_pasted` row) if that is ever seen.
        let marks = pasted::marks(session_id).await?;
        if !marks.contains_key(&pasted::hash(text)) {
            return Ok(());
        }
        let (typed, _) = pasted::split(text, &marks);
        let Some((everywhere, said)) = asked(&typed) else {
            return Ok(());
        };
        let saved = memories::add(Draft {
            body: sentence(said),
            kind: MemoryKind::Rule,
            why: None,
            project_id: (!everywhere).then(|| project_id.to_owned()),
            via: MemoryVia::Session,
            source: Some((session_id.to_owned(), seq)),
        })
        .await;
        // Said before: it is kept already.
        match saved {
            Err(error) if error.status() == 409 => Ok(()),
            saved => saved.map(|_| ()),
        }
    };
    let saved: laravel::Result<()> = saved.await;
    if let Err(error) = saved {
        tracing::warn!(session = session_id, %error, "couldn't save what a prompt asked to be remembered");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_prompt_that_is_nothing_but_remember_is_a_memory() {
        assert_eq!(
            asked("remember: use pnpm here, never npm"),
            Some((false, "use pnpm here, never npm"))
        );
        assert_eq!(
            asked("Please remember: tests need Postgres"),
            Some((false, "tests need Postgres"))
        );
        assert_eq!(
            asked("Remember everywhere: short answers first"),
            Some((true, "short answers first"))
        );
        assert_eq!(
            asked("remember this: one change per pull request"),
            Some((false, "one change per pull request"))
        );
        // A task, a question, too little, or more than one paragraph.
        assert_eq!(asked("remember to run the tests, then fix the login"), None);
        assert_eq!(asked("remember the bug from yesterday? fix it"), None);
        assert_eq!(asked("remember: what did we decide about the queue?"), None);
        assert_eq!(asked("remember: pnpm"), None);
        assert_eq!(asked("remember: use pnpm"), Some((false, "use pnpm")));
        // Said in passing, with the task after it.
        assert_eq!(
            asked("Remember that script for the importer, run it again"),
            None
        );
        assert_eq!(
            asked("remember: use pnpm here\n\nnow fix the login redirect"),
            None
        );
        assert_eq!(asked("fix the login and remember: use pnpm"), None);
    }

    #[test]
    fn what_was_said_is_saved_as_a_sentence() {
        assert_eq!(sentence("main is protected"), "main is protected.");
        assert_eq!(sentence("never squash!"), "never squash!");
    }
}
