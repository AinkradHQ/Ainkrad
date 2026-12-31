//! Whether something the person typed is kept as a memory: only what reads as lasting and came
//! out of the writer as a sentence of their own ([`crate::brain::suggest`] gathers both). The
//! person answers with the sentence in front of them, so every answer checks the pick. Once the
//! checks allow it the kind may act: what is the person's words alone ([`Facts::own`]) is then
//! saved without them, and a spot check that says no takes it back.

use ainkrad_decide::{Choice, Ranking, Rules};
use serde::{Deserialize, Serialize};

use super::Kind;
use super::model::{Asks, Judged};
use crate::models::Level;

/// The kind.
pub const KIND: Kind = Kind {
    id: "brain.keep",
    title: "Which lessons the Brain keeps",
    rules: 1,
    first: Level::Suggest,
    shown: true,
    asks: Some(&ASKS),
    again: |facts| Some(decide(&serde_json::from_value(facts.clone()).ok()?)),
};

/// The option that saves the memory.
pub const KEEP: &str = "keep";
/// The option that doesn't, for good: the same lesson isn't proposed again.
pub const SKIP: &str = "skip";

/// The least a typed turn must read as lasting, in thousandths: how much nearer it is to made-up
/// lasting instructions than to made-up ordinary requests (`crate::brain::lasting`). Loose on
/// purpose: on 182 real typed turns this kept 9 in 10 of the lasting ones and a third of all.
const LASTING: i64 = -8;

/// What a decision model is asked about a typed turn, in place of the local score. The cases
/// are made up: a model reads them right before its answer decides.
const ASKS: Asks = Asks {
    instructions: "An engineer typed this to their AI coding agent. Does it state something that should also hold in future sessions: a rule, a preference, how something is done, or a decision with its reason? Answer no for a request about the task at hand, a question, or a remark on how it is going.",
    state: |words| serde_json::json!({ "said": words }),
    yes: KEEP,
    cases: &[
        (
            "from now on always run the linter before every commit",
            true,
        ),
        ("we never deploy on a friday, keep that in mind", true),
        ("I prefer small pull requests, one change each", true),
        (
            "remember that the staging database is rebuilt every night",
            true,
        ),
        (
            "use pnpm in this repo, not npm, the lockfile is pnpm's",
            true,
        ),
        (
            "we decided to keep the old endpoint until march because two clients still call it",
            true,
        ),
        (
            "tests go in the tests folder next to the crate, never inside src",
            true,
        ),
        (
            "always target the development branch with pull requests",
            true,
        ),
        (
            "commit messages here are conventional commits with the part as scope",
            true,
        ),
        (
            "don't add comments that say what the code does, only why",
            true,
        ),
        ("fix the failing login test", false),
        (
            "what does this function return when the list is empty?",
            false,
        ),
        ("ok that works now, thanks", false),
        (
            "rename the variable to count and run the tests again",
            false,
        ),
        ("why is the build so slow today?", false),
        ("add a button that exports the table as csv", false),
        ("still not working, the page is blank", false),
        ("can you show me the diff before you commit?", false),
        ("continue", false),
        ("open a pull request for this branch", false),
    ],
};

/// What the decision is given. Never the words themselves.
#[derive(Debug, Serialize, Deserialize)]
pub struct Facts {
    /// Why the turn was looked at: `repeat`, `remember` or `correction`.
    pub signal: String,
    /// How lasting the typed turn reads, in thousandths.
    pub lasting: i64,
    /// Why no sentence came of it; `None` when the writer wrote one that passed the checks.
    pub refused: Option<String>,
    /// It is the person's words alone: a prompt its sender saw them type, and no answer to
    /// the agent. Only that is saved without them.
    #[serde(default)]
    pub own: bool,
    /// What the kind's decision model said of the turn, when one was asked.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<Judged>,
}

struct Way(&'static str, &'static str);

impl Choice for Way {
    fn id(&self) -> &str {
        self.0
    }
    fn label(&self) -> &str {
        self.1
    }
}

impl Facts {
    /// Whether the turn reads as lasting. One the person asked to be remembered does; else a
    /// model whose answer decides says, and without one the local score.
    pub fn lasts(&self) -> bool {
        let model = self.model.as_ref().and_then(Judged::says);
        self.signal == "remember" || model.unwrap_or(self.lasting >= LASTING)
    }

    /// `model` when a decision model's answer was what decided, else `rules`.
    pub fn decider(&self) -> &'static str {
        let decided = self.signal != "remember" && self.model.as_ref().is_some_and(|m| m.live);
        if decided { "model" } else { "rules" }
    }
}

/// Decides: keep, unless the turn doesn't read as lasting or no sentence came of it.
pub fn decide(facts: &Facts) -> Ranking {
    let reads = facts.lasts();
    let refused = facts.refused.clone();
    Rules::new()
        .filter("Nothing to choose.", move |way: &Way| match way.0 {
            KEEP if !reads => Some("It doesn't read as something that lasts".to_owned()),
            KEEP => refused.clone(),
            _ => None,
        })
        .score("keeps", |way| i64::from(way.0 == KEEP))
        .rank(&[Way(KEEP, "Keep"), Way(SKIP, "Skip")])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn facts(signal: &str, lasting: i64, refused: Option<&str>) -> Facts {
        Facts {
            signal: signal.into(),
            lasting,
            refused: refused.map(str::to_owned),
            own: true,
            model: None,
        }
    }

    #[test]
    fn a_lasting_turn_with_a_sentence_is_kept() {
        let ranking = decide(&facts("repeat", 12, None));
        assert_eq!(ranking.chosen.as_deref(), Some(KEEP));
        assert!(ranking.candidates.iter().all(|way| way.rejected.is_none()));
    }

    #[test]
    fn an_ordinary_turn_is_skipped_unless_the_person_asked_for_it() {
        assert_eq!(
            decide(&facts("repeat", LASTING - 1, None))
                .chosen
                .as_deref(),
            Some(SKIP)
        );
        assert_eq!(
            decide(&facts("remember", LASTING - 1, None))
                .chosen
                .as_deref(),
            Some(KEEP)
        );
    }

    #[test]
    fn a_turn_the_writer_refused_is_skipped_with_its_reason() {
        let ranking = decide(&facts("correction", 40, Some("Nothing in it lasts")));
        assert_eq!(ranking.chosen.as_deref(), Some(SKIP));
        let keep = ranking.candidates.iter().find(|way| way.id == KEEP);
        assert_eq!(
            keep.and_then(|way| way.rejected.as_deref()),
            Some("Nothing in it lasts")
        );
    }
}
