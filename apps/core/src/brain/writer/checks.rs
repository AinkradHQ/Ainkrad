//! What code accepts of the writer's answer: one sentence of the person's own, of a kind the
//! Brain has, never a question and never the agent's words.

use ainkrad_protocol::api::MemoryKind;

use super::{Answer, Lesson, Written};
use crate::brain::memories;

/// The longest sentence it may write: a memory is one sentence.
const SENTENCE: usize = 240;
/// A run of this many words that is in the agent's message and not in the person's turn means
/// the sentence was taken from the agent.
const RUN: usize = 5;

/// The words of `text`, lowercase, without punctuation.
fn words(text: &str) -> Vec<String> {
    text.split(|c: char| !c.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .map(str::to_lowercase)
        .collect()
}

/// `text` holds a run of [`RUN`] words that the agent's message has and the person's turn hasn't.
fn taken(text: &str, typed: &str, before: &str) -> bool {
    // Spaces around each, so a run only matches whole words.
    let spaced = |words: &[String]| format!(" {} ", words.join(" "));
    let (typed, before) = (spaced(&words(typed)), spaced(&words(before)));
    words(text).windows(RUN).any(|run| {
        let run = spaced(run);
        before.contains(&run) && !typed.contains(&run)
    })
}

/// The model's answer as code accepts it: one sentence of the person's own, of a kind the Brain
/// has, never a question and never the agent's words.
pub(super) fn checked(answer: Answer, typed: &str, before: &str, notes: &[String]) -> Written {
    let nothing = |why: &str| Written::Nothing(why.to_owned());
    let note = (1..=notes.len())
        .contains(&answer.note)
        .then(|| answer.note - 1);
    // As the table tells two memories apart (`memories_said_once`): without case and its end.
    let said = |text: &str| text.trim_end_matches(['.', '!', ' ']).to_lowercase();
    let equal = |text: &str| notes.iter().position(|note| said(note) == said(text));
    // Only a note it was given can say the same: the one it names, or the one that reads so.
    // Models answer "same" with nothing to keep, as nothing new is; then the note must be named.
    if answer.relation == "same" && (answer.keep && !notes.is_empty() || note.is_some()) {
        return Written::Known(note.or_else(|| equal(&answer.sentence)));
    }
    if !answer.keep {
        return nothing("Nothing in it lasts");
    }
    let Ok(body) = memories::line(&answer.sentence, "the memory") else {
        return nothing("The writer wrote no sentence");
    };
    if body.chars().count() > SENTENCE || body.ends_with('?') {
        return nothing("The writer wrote no single sentence");
    }
    if taken(&body, typed, before) {
        return nothing("The sentence repeats the agent, not you");
    }
    let Some(kind) = MemoryKind::named(&answer.kind) else {
        return nothing("The writer gave it no kind");
    };
    if let Some(same) = equal(&body) {
        return Written::Known(Some(same));
    }
    let why = memories::line(&answer.why, "the reason").ok();
    Written::Lesson(Lesson {
        body: match body.ends_with(['.', '!']) {
            true => body,
            false => format!("{body}."),
        },
        kind,
        why: why.filter(|why| !taken(why, typed, before)),
        replaces: note.filter(|_| answer.relation == "replaces"),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn answer(sentence: &str, relation: &str, note: usize) -> Answer {
        Answer {
            keep: true,
            sentence: sentence.into(),
            kind: "rule".into(),
            why: String::new(),
            relation: relation.into(),
            note,
        }
    }

    #[test]
    fn a_sentence_taken_from_the_agent_is_refused() {
        let typed = "no, we use tabs here, not spaces";
        let before = "I will also delete the old backups every night from now on.";
        let written = checked(
            answer("Delete the old backups every night.", "new", 0),
            typed,
            before,
            &[],
        );
        assert_eq!(
            written,
            Written::Nothing("The sentence repeats the agent, not you".into())
        );
        let own = checked(answer("Use tabs, not spaces", "new", 0), typed, before, &[]);
        assert!(matches!(own, Written::Lesson(lesson) if lesson.body == "Use tabs, not spaces."));
        // A run matches whole words: "abs" is not the agent's "tabs".
        assert!(!taken(
            "abs in every file here",
            "",
            "use tabs in every file here"
        ));
    }

    #[test]
    fn a_question_a_long_text_or_an_unknown_note_is_not_a_lesson() {
        let notes = [
            "Use spaces.".to_owned(),
            "Run the linter.".to_owned(),
            "Sign commits.".to_owned(),
        ];
        assert!(matches!(
            checked(answer("Should we use tabs?", "new", 0), "", "", &[]),
            Written::Nothing(_)
        ));
        assert!(matches!(
            checked(answer(&"word ".repeat(80), "new", 0), "", "", &[]),
            Written::Nothing(_)
        ));
        // The note it names is the one said again, else the one that reads the same; without
        // either, it is still known.
        assert_eq!(
            checked(answer("Use tabs.", "same", 0), "", "", &notes),
            Written::Known(None)
        );
        assert_eq!(
            checked(answer("Run the linter", "same", 0), "", "", &notes),
            Written::Known(Some(1))
        );
        // As real models answer it: said already, so nothing to keep. Unnamed, that is no memory's.
        let unkept = |note| Answer {
            keep: false,
            ..answer("", "same", note)
        };
        assert_eq!(checked(unkept(2), "", "", &notes), Written::Known(Some(1)));
        assert!(matches!(
            checked(unkept(0), "", "", &notes),
            Written::Nothing(_)
        ));
        assert_eq!(
            checked(answer("Use tabs.", "same", 1), "", "", &notes),
            Written::Known(Some(0))
        );
        // "same" without a note to be the same as is a lesson; a note's own words are known.
        assert!(matches!(
            checked(answer("Use tabs.", "same", 0), "", "", &[]),
            Written::Lesson(_)
        ));
        assert_eq!(
            checked(answer("run the linter", "replaces", 1), "", "", &notes),
            Written::Known(Some(1))
        );
        let replaces = |note| match checked(answer("Use tabs.", "replaces", note), "", "", &notes) {
            Written::Lesson(lesson) => lesson.replaces,
            _ => panic!("a lesson"),
        };
        assert_eq!(
            (replaces(2), replaces(4), replaces(0)),
            (Some(1), None, None)
        );
    }
}
