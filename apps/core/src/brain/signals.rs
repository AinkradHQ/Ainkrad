//! What in a typed turn says it may last: the cues that choose which turns the Brain looks at
//! ([`of`]), and whether a turn reads as an answer to the agent ([`answers`]).

use ainkrad_protocol::api::SuggestionSignal;

use super::record::WORDS;

/// Words that ask for something to be kept, anywhere in a turn.
// ponytail: English cues, like "remember: …" itself. They only choose which turns are looked at;
// the writer decides, and what it misses comes back as a repeat.
const REMEMBER: [&str; 7] = [
    "remember",
    "from now on",
    "don't forget",
    "do not forget",
    "keep in mind",
    "in the future",
    "going forward",
];
/// How a turn that corrects the agent starts.
const CORRECTS: [&str; 14] = [
    "no,",
    "no ",
    "don't ",
    "do not ",
    "stop ",
    "never ",
    "i said",
    "i told you",
    "not what i",
    "that's not",
    "that is not",
    "wrong",
    "why did you",
    "you forgot",
];
/// How a turn that answers the agent starts, besides the [`CORRECTS`]: its first word.
const REPLIES: [&str; 14] = [
    "no", "nope", "nah", "yes", "yeah", "yep", "ok", "okay", "sure", "right", "correct", "exactly",
    "good", "fine",
];

/// Why a turn that says `said` may last, if anything says so; `repeats`: the person said the
/// same in an earlier session.
pub(super) fn of(said: &str, repeats: bool) -> Option<SuggestionSignal> {
    if said.split_whitespace().count() < WORDS {
        return None;
    }
    let said = plain(said);
    if REMEMBER.iter().any(|cue| said.contains(cue)) {
        Some(SuggestionSignal::Remember)
    } else if repeats {
        Some(SuggestionSignal::Repeat)
    } else {
        corrects(&said).then_some(SuggestionSignal::Correction)
    }
}

/// `said` as the cues are written: lower case, with a typed apostrophe for a curly one.
fn plain(said: &str) -> String {
    said.trim().to_lowercase().replace('’', "'")
}

fn corrects(said: &str) -> bool {
    CORRECTS.iter().any(|cue| said.starts_with(cue))
}

/// Whether `said` starts as an answer to the agent ("no, …", "Yes. Do that from now on"), which
/// only the agent's message explains: such words are never the person's alone.
// ponytail: by how it starts. "do that from now on" passes, and the writer, without the
// agent's message, has nothing to make a sentence of. Ask whenever a turn says "that" or "it"
// if such lessons get saved.
pub(super) fn answers(said: &str) -> bool {
    let said = plain(said);
    let mut words = said.split(|c: char| !c.is_alphanumeric());
    let first = words.find(|word| !word.is_empty());
    corrects(&said) || first.is_some_and(|word| REPLIES.contains(&word))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_turn_that_starts_as_a_reply_answers_the_agent() {
        for reply in [
            "no, never do that",
            "No. Don't do that going forward please",
            "nope, never do that from now on",
            "yes, do that from now on",
            "OK - keep doing it that way in the future",
            "never touch that file again",
            "Don’t do that from now on please",
            "- no. Don't do that going forward",
        ] {
            assert!(answers(reply), "{reply}");
        }
        for own in [
            "from now on always run the linter before every commit",
            "remember that the nightly job needs the cache",
            "note: okay is not a word we use in commit messages",
        ] {
            assert!(!answers(own), "{own}");
        }
    }
}
