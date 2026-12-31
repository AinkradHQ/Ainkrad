//! Whether something the person typed is kept as a memory: only what reads as lasting and came
//! out of the writer as a sentence of their own ([`crate::brain::suggest`] gathers both). The
//! person answers with the sentence in front of them, so every answer checks the pick. Once the
//! checks allow it the kind may act: what is the person's words alone ([`Facts::own`]) is then
//! saved without them, and a spot check that says no takes it back.

use ainkrad_decide::{Choice, Ranking, Rules};
use serde::{Deserialize, Serialize};

use super::Kind;
use crate::models::Level;

/// The kind.
pub const KIND: Kind = Kind {
    id: "brain.keep",
    title: "Which lessons the Brain keeps",
    rules: 1,
    first: Level::Suggest,
    shown: true,
    alone: true,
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

/// What the decision is given. Never the words themselves.
#[derive(Debug, Serialize, Deserialize)]
pub struct Facts {
    /// Why the turn was looked at: `repeat`, `remember` or `correction`.
    pub signal: String,
    /// How lasting the typed turn reads, in thousandths.
    pub lasting: i64,
    /// Why no sentence came of it; `None` when the writer wrote one that passed the checks.
    pub refused: Option<String>,
    /// It is the person's words alone: typed into a prompt whose sender marks what was pasted,
    /// and no answer to the agent. Only that is saved without them.
    #[serde(default)]
    pub own: bool,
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

/// Whether a turn with these facts reads as lasting. One the person asked to be remembered does.
pub fn lasting(signal: &str, score: i64) -> bool {
    signal == "remember" || score >= LASTING
}

/// Decides: keep, unless the turn doesn't read as lasting or no sentence came of it.
pub fn decide(facts: &Facts) -> Ranking {
    let reads = lasting(&facts.signal, facts.lasting);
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
