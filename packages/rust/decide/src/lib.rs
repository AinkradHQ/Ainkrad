//! How Ainkrad decides between options without a model: rules filter them, scores order what is
//! left, and every option keeps the reason it lost. The result ([`Ranking`]) is what the decision
//! record stores, so a choice can be explained and replayed later.

pub mod trust;

use serde::{Deserialize, Serialize};

/// Something that can be chosen.
pub trait Choice {
    /// What the record and the caller know it by.
    fn id(&self) -> &str;
    /// Its name for people; the last tie-break, so equal options always rank the same way.
    fn label(&self) -> &str;
}

/// One option as the decision saw it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Candidate {
    /// Its [`Choice::id`].
    pub id: String,
    /// Its [`Choice::label`].
    pub label: String,
    /// Why a rule took it out, in one sentence. `None`: it was scored.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rejected: Option<String>,
    /// Its scores in order of weight: the first decides, the next breaks ties. Higher wins.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub scores: Vec<Score>,
}

/// One named score of a candidate.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Score {
    /// What was measured, like `free_slots`.
    pub name: String,
    /// How much of it this candidate has.
    pub value: i64,
}

/// A decision's outcome: the options in the order they were given, and the one chosen.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Ranking {
    /// The chosen candidate's id. `None`: every option was ruled out.
    pub chosen: Option<String>,
    /// Why nothing could be chosen, for the person: the message of the rule that left no option.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub blocked: Option<String>,
    /// Every option, with why it lost or how it scored.
    pub candidates: Vec<Candidate>,
}

type Why<T> = Box<dyn Fn(&T) -> Option<String> + Send + Sync>;
type Value<T> = Box<dyn Fn(&T) -> i64 + Send + Sync>;

/// The rules of one kind of decision: filters in order, then scores in order of weight.
pub struct Rules<T> {
    filters: Vec<(String, Why<T>)>,
    scores: Vec<(&'static str, Value<T>)>,
}

impl<T: Choice> Default for Rules<T> {
    fn default() -> Self {
        Self {
            filters: Vec::new(),
            scores: Vec::new(),
        }
    }
}

impl<T: Choice> Rules<T> {
    /// Rules that accept every option and prefer none: add filters and scores.
    pub fn new() -> Self {
        Self::default()
    }

    /// Adds a rule that takes options out: `why` says the reason for one, and `none_left` is
    /// what the person reads when this rule leaves no option at all.
    #[must_use]
    pub fn filter(
        mut self,
        none_left: impl Into<String>,
        why: impl Fn(&T) -> Option<String> + Send + Sync + 'static,
    ) -> Self {
        self.filters.push((none_left.into(), Box::new(why)));
        self
    }

    /// Adds a score, less weighty than the ones before it. Higher wins.
    #[must_use]
    pub fn score(
        mut self,
        name: &'static str,
        value: impl Fn(&T) -> i64 + Send + Sync + 'static,
    ) -> Self {
        self.scores.push((name, Box::new(value)));
        self
    }

    /// Decides among `options`: each filter in turn takes out what it rejects, and stops the
    /// decision when it leaves nothing; the rest are ordered by score, then by label.
    pub fn rank(&self, options: &[T]) -> Ranking {
        let mut candidates: Vec<Candidate> = options
            .iter()
            .map(|option| Candidate {
                id: option.id().to_owned(),
                label: option.label().to_owned(),
                rejected: None,
                scores: Vec::new(),
            })
            .collect();
        for (none_left, why) in &self.filters {
            for (option, candidate) in options.iter().zip(&mut candidates) {
                if candidate.rejected.is_none() {
                    candidate.rejected = why(option);
                }
            }
            if candidates
                .iter()
                .all(|candidate| candidate.rejected.is_some())
            {
                return Ranking {
                    chosen: None,
                    blocked: Some(none_left.clone()),
                    candidates,
                };
            }
        }
        for (option, candidate) in options.iter().zip(&mut candidates) {
            if candidate.rejected.is_none() {
                candidate.scores = (self.scores.iter())
                    .map(|(name, value)| Score {
                        name: (*name).to_owned(),
                        value: value(option),
                    })
                    .collect();
            }
        }
        let values = |candidate: &Candidate| -> Vec<i64> {
            candidate.scores.iter().map(|s| s.value).collect()
        };
        let chosen = (candidates.iter())
            .filter(|candidate| candidate.rejected.is_none())
            .min_by(|a, b| {
                values(b)
                    .cmp(&values(a))
                    .then_with(|| a.label.cmp(&b.label))
            })
            .map(|candidate| candidate.id.clone());
        Ranking {
            chosen,
            blocked: None,
            candidates,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Box_ {
        name: &'static str,
        online: bool,
        free: i64,
        knows: bool,
    }

    impl Choice for Box_ {
        fn id(&self) -> &str {
            self.name
        }
        fn label(&self) -> &str {
            self.name
        }
    }

    fn rules() -> Rules<Box_> {
        Rules::new()
            .filter("Nothing is online.", |b: &Box_| {
                (!b.online).then(|| "offline".to_owned())
            })
            .score("free", |b| b.free)
            .score("knows", |b| i64::from(b.knows))
    }

    fn option(name: &'static str, online: bool, free: i64, knows: bool) -> Box_ {
        Box_ {
            name,
            online,
            free,
            knows,
        }
    }

    #[test]
    fn the_first_score_decides_and_the_next_breaks_ties() {
        let options = [
            option("a", true, 1, true),
            option("b", true, 2, false),
            option("c", true, 2, true),
        ];
        assert_eq!(rules().rank(&options).chosen.as_deref(), Some("c"));
    }

    #[test]
    fn equal_options_go_by_label() {
        let options = [option("zed", true, 1, false), option("amy", true, 1, false)];
        assert_eq!(rules().rank(&options).chosen.as_deref(), Some("amy"));
    }

    #[test]
    fn a_rejected_option_says_why_and_is_never_chosen() {
        let options = [option("a", false, 9, true), option("b", true, 0, false)];
        let ranking = rules().rank(&options);
        assert_eq!(ranking.chosen.as_deref(), Some("b"));
        assert_eq!(ranking.candidates[0].rejected.as_deref(), Some("offline"));
        assert!(ranking.candidates[0].scores.is_empty());
        assert_eq!(
            ranking.candidates[1].scores[0],
            Score {
                name: "free".into(),
                value: 0
            }
        );
    }

    #[test]
    fn a_rule_that_leaves_nothing_says_so_even_with_no_options() {
        let ranking = rules().rank(&[option("a", false, 1, false)]);
        assert_eq!(
            (ranking.chosen, ranking.blocked.as_deref()),
            (None, Some("Nothing is online."))
        );
        assert_eq!(
            rules().rank(&[]).blocked.as_deref(),
            Some("Nothing is online.")
        );
    }

    #[test]
    fn the_options_keep_the_order_they_came_in() {
        let options = [option("b", true, 1, false), option("a", true, 5, false)];
        let ids: Vec<String> = rules()
            .rank(&options)
            .candidates
            .into_iter()
            .map(|c| c.id)
            .collect();
        assert_eq!(ids, ["b", "a"]);
    }
}
