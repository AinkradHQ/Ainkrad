//! Which of an agent's accounts a session uses: the first usable one in the owner's priority
//! order, never the one that was just refused.

use ainkrad_decide::{Choice, Ranking, Rules};
use laravel::db;
use serde::{Deserialize, Serialize};

use super::{Kind, Made, trust};
use crate::logins;
use crate::models::{Level, Login};

/// The kind.
pub const KIND: Kind = Kind {
    id: "session.account",
    title: "Which account an AI Session uses",
    rules: 1,
    first: Level::Watch,
    shown: false,
    asks: None,
    again: |facts| Some(decide(&serde_json::from_value(facts.clone()).ok()?)),
};

/// What the decision is given.
#[derive(Debug, Serialize, Deserialize)]
pub struct Facts {
    /// The agent whose accounts these are.
    pub agent: String,
    /// The account the session is leaving, which was just refused.
    pub except: Option<String>,
    /// The agent's accounts in priority order.
    pub accounts: Vec<Account>,
}

/// One account as the decision sees it. Never its value.
#[derive(Debug, Serialize, Deserialize)]
pub struct Account {
    pub id: String,
    pub label: String,
    /// 1 is tried first. Of one that can't be read: its place in that order.
    pub priority: i32,
    /// Why it can't be used now; `None` when it can.
    pub unusable: Option<String>,
}

impl Choice for Account {
    fn id(&self) -> &str {
        &self.id
    }
    fn label(&self) -> &str {
        &self.label
    }
}

/// Decides. Nothing chosen means the agent has no usable account ([`logins::none_usable`] says
/// which of its reasons applies).
pub fn decide(facts: &Facts) -> Ranking {
    let except = facts.except.clone();
    Rules::new()
        .filter("No other account.", move |account: &Account| {
            (Some(&account.id) == except.as_ref()).then(|| "It was just refused".to_owned())
        })
        .filter("No account can be used now.", |account| {
            account.unusable.clone()
        })
        .score("priority", |account| -i64::from(account.priority))
        .rank(&facts.accounts)
}

/// The facts for a session of `agent` that can't use `except`, with the accounts they are about.
pub async fn facts(agent: &str, except: Option<&str>) -> laravel::Result<(Facts, Vec<Login>)> {
    let ids = db::table("logins")
        .filter(db::col("agent").eq(agent))
        .order_by(db::col("priority").asc())
        .pluck::<String>("id")
        .await?;
    let mut readable = Vec::with_capacity(ids.len());
    let mut accounts = Vec::with_capacity(ids.len());
    for (place, id) in ids.into_iter().enumerate() {
        match logins::readable(&id).await {
            Some(account) => {
                accounts.push(Account {
                    id,
                    label: account.label.clone(),
                    priority: account.priority,
                    unusable: account.unusable().map(str::to_owned),
                });
                readable.push(account);
            }
            // No row, or a value that doesn't decrypt: all that is known of it is its place.
            None => accounts.push(Account {
                id,
                label: String::new(),
                priority: i32::try_from(place + 1).unwrap_or(i32::MAX),
                unusable: Some("It can't be read".to_owned()),
            }),
        }
    }
    Ok((
        Facts {
            agent: agent.to_owned(),
            except: except.map(str::to_owned),
            accounts,
        },
        readable,
    ))
}

/// Records that the person asked for the account `id` for `session`, beside what the rules
/// would have picked. Not a check of the rules: it may be a default, sent with every session.
pub async fn asked_for(agent: &str, id: &str, session: &str) {
    let facts = match facts(agent, None).await {
        Ok((facts, _)) => facts,
        Err(error) => {
            tracing::error!(%error, "couldn't read the accounts a person chose among");
            return;
        }
    };
    let own = decide(&facts);
    let ranking = Ranking {
        chosen: Some(id.to_owned()),
        blocked: None,
        candidates: own.candidates,
    };
    super::record(Made {
        kind: &KIND,
        subject: Some(session),
        level: trust::level(&KIND).await,
        decider: "human",
        pick: own.chosen,
        check: None,
        can_wait: false,
        facts: &facts,
        ranking: &ranking,
        before: None,
    })
    .await;
}

#[cfg(test)]
mod tests {
    use super::*;

    fn account(id: &str, priority: i32, unusable: Option<&str>) -> Account {
        Account {
            id: id.into(),
            label: id.into(),
            priority,
            unusable: unusable.map(str::to_owned),
        }
    }

    fn facts(except: Option<&str>, accounts: Vec<Account>) -> Facts {
        Facts {
            agent: "claude".into(),
            except: except.map(str::to_owned),
            accounts,
        }
    }

    #[test]
    fn the_first_usable_account_in_priority_order_is_chosen() {
        let accounts = vec![
            account("a", 1, Some("It is at its usage limit")),
            account("b", 2, None),
            account("c", 3, None),
        ];
        assert_eq!(decide(&facts(None, accounts)).chosen.as_deref(), Some("b"));
    }

    #[test]
    fn the_account_just_refused_is_never_chosen_again() {
        let ranking = decide(&facts(
            Some("a"),
            vec![account("a", 1, None), account("b", 2, None)],
        ));
        assert_eq!(ranking.chosen.as_deref(), Some("b"));
        assert_eq!(
            ranking.candidates[0].rejected.as_deref(),
            Some("It was just refused")
        );
        assert_eq!(
            decide(&facts(Some("a"), vec![account("a", 1, None)])).chosen,
            None
        );
    }

    #[test]
    fn no_account_means_no_choice() {
        assert_eq!(decide(&facts(None, vec![])).chosen, None);
    }
}
