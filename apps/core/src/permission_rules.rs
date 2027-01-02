//! The kinds of command the person always allows in a project: their own standing answer, made
//! from a request ("Always allow `gh run view` in Lanterna") and theirs to take back. A request
//! of such a kind is answered with its allow-once option at once, in every mode, like one of a
//! lane the session allows. This is not Core deciding ([`crate::decisions::permission`] never
//! answers a command): the person said it, for one kind.
//!
//! Only one plain command that runs inside the session's folder has a kind
//! ([`permission::kind`]), so a bundle, a pipe, a redirect or a path outside the folder is never
//! covered, and neither is an edit.
// ponytail: an agent's shell keeps the folder an earlier `cd` left it in, which a request
// doesn't show: a rule answers by the command's words, as the agent's own "always" did.

use ainkrad_protocol::api;
use ainkrad_protocol::ids::PermissionRuleId;
use laravel::db;
use laravel::model::{create, update};
use serde_json::json;

use crate::decisions::permission;
use crate::event_log;
use crate::http::errors::problem;
use crate::models::{PermissionRule, Project, Session};
use crate::{session_actions, session_state};

/// Every rule, by project, newest first.
pub async fn list() -> laravel::Result<Vec<api::PermissionRule>> {
    let live: Vec<String> = db::table("projects")
        .filter(db::col("deleted_at").is_null())
        .pluck("id")
        .await?;
    let rules = PermissionRule::query()
        .filter(PermissionRule::project_id.is_in(&live))
        .order_by(PermissionRule::project_id)
        .order_by(PermissionRule::created_at.desc())
        .get()
        .await?;
    Ok(rules.iter().map(PermissionRule::to_api).collect())
}

/// The person always allows the kind of `session`'s open request `ask_id`, starting with it:
/// the request is allowed once, then the rule is kept.
pub async fn keep(session_id: &str, ask_id: &str) -> laravel::Result<api::PermissionRule> {
    let session =
        (Session::find(session_id).await?).ok_or_else(|| problem(404, "Session not found."))?;
    let ask = session_state::pending(&session.pending_ask).filter(|ask| ask.ask_id == ask_id);
    let Some(ask) = ask else {
        return Err(problem(409, "That question isn't open any more."));
    };
    let (Some(kind), Some(once)) = (permission::kind(&ask), permission::once(&ask)) else {
        return Err(problem(
            422,
            "Only one plain command that runs in the session's folder can always be allowed.",
        ));
    };
    if !live(&session.project_id).await? {
        return Err(problem(404, "Project not found."));
    }
    let (project, option) = (session.project_id.clone(), once.option_id.clone());
    session_actions::answer(session, ask.ask_id.clone(), option).await?;
    kept(&project, &kind, Some(session_id)).await
}

/// Puts back a rule the person removed.
pub async fn restore(project_id: &str, kind: &str) -> laravel::Result<api::PermissionRule> {
    if !live(project_id).await? {
        return Err(problem(404, "Project not found."));
    }
    if !permission::is_kind(kind) {
        return Err(problem(422, "That isn't a kind of command."));
    }
    kept(project_id, kind, None).await
}

/// The rule for `kind` in `project`: the one there is, else a new one. Of two calls at once the
/// second finds the first's.
async fn kept(
    project: &str,
    kind: &str,
    session: Option<&str>,
) -> laravel::Result<api::PermissionRule> {
    let made = db::transaction(async |_| {
        if let Some(rule) = find(project, kind).await? {
            return Ok(rule.to_api());
        }
        let rule = create!(PermissionRule {
            id: String::from(PermissionRuleId::generate()),
            project_id: project.to_owned(),
            kind: kind.to_owned(),
            session_id: session.map(str::to_owned),
            used: 0,
            used_at: None::<laravel::time::Timestamp>,
        })
        .await?;
        changed(&rule.id).await?;
        Ok(rule.to_api())
    })
    .await;
    match made {
        Err(error) if db::is_unique_violation(&error) => {
            let rule = find(project, kind).await?.ok_or(error)?;
            Ok(rule.to_api())
        }
        made => made,
    }
}

/// Commands of the rule's kind ask again.
pub async fn remove(id: &str) -> laravel::Result<()> {
    db::transaction(async |_| {
        let rule = (PermissionRule::query()
            .filter(PermissionRule::id.eq(id))
            .first()
            .await?)
            .ok_or_else(|| problem(404, "There is no such rule."))?;
        rule.delete().await?;
        changed(id).await
    })
    .await
}

/// The person's rule that answers `ask` of `session`, and the option to answer it with. None
/// does once the session took something in from outside its folder ([`permission::took_in`]):
/// the command may be that text's idea. Requests the person refused stop Ainkrad's answers,
/// not their own rules.
pub async fn answering(
    session: &Session,
    ask: &api::Ask,
) -> laravel::Result<Option<(PermissionRule, String)>> {
    if permission::took_outside_text(session) {
        return Ok(None);
    }
    let (Some(kind), Some(once)) = (permission::kind(ask), permission::once(ask)) else {
        return Ok(None);
    };
    if !live(&session.project_id).await? {
        return Ok(None);
    }
    let rule = find(&session.project_id, &kind).await?;
    Ok(rule.map(|rule| (rule, once.option_id.clone())))
}

/// `rule` answered a request.
pub async fn used(mut rule: PermissionRule) -> laravel::Result<()> {
    update!(rule {
        used: rule.used.saturating_add(1),
        used_at: Some(laravel::now()),
    })
    .await?;
    changed(&rule.id).await
}

/// Whether `project` is still there: a deleted one's rules answer nothing, and it takes no new
/// one.
async fn live(project: &str) -> laravel::Result<bool> {
    let project = Project::find(project).await?;
    Ok(project.is_some_and(|project| project.deleted_at.is_none()))
}

async fn find(project: &str, kind: &str) -> laravel::Result<Option<PermissionRule>> {
    PermissionRule::query()
        .filter(PermissionRule::project_id.eq(project))
        .filter(PermissionRule::kind.eq(kind))
        .first()
        .await
}

async fn changed(id: &str) -> laravel::Result<()> {
    event_log::append("permission_rules.changed", id, json!({ "id": id })).await?;
    Ok(())
}
