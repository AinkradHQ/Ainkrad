//! What Core asks of a session's worktree, each answered with one `reply`:
//!
//! - `session.push` pushes one of its branches, committing what is left on the one checked out,
//!   so Core can open a pull request from it (`reply` [`PushReply`]);
//! - `session.branch` names the branch checked out (`reply` [`BranchesReply`]);
//! - `session.revert` takes one hunk back, and `session.rewind` puts the files back as a
//!   checkpoint holds them (`reply {}`);
//! - `session.files` lists its files for `@` mentions (`reply {files}`);
//! - `session.diff` computes its changes (`reply {files}`, see [`crate::diff`]).
//!
//! Every answer is redacted, logged when it fails, and sent before Core stops waiting.

use std::sync::Arc;
use std::time::Duration;

use ainkrad_protocol::api::Update;
use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::{GitHub, PUSH_WITHIN, PushReply, REPLY_WITHIN, ReplyError, Up};
use serde_json::{Value, json};

use crate::session::Shared;

/// Answer this long before Core gives up, so the reply is never late.
const MARGIN: Duration = Duration::from_secs(1);

/// Runs `work` on a blocking thread and replies with its data, or with why it failed: redacted,
/// logged, and with a code Core can tell apart. `what` finishes "couldn't …" in the log.
pub(crate) async fn answer<F>(
    shared: Arc<Shared>,
    req: u64,
    session_id: SessionId,
    what: &'static str,
    within: Duration,
    work: F,
) where
    F: FnOnce(&Shared, &str) -> crate::Result<Value> + Send + 'static,
{
    let worker = Arc::clone(&shared);
    let id = session_id.to_string();
    let task = tokio::task::spawn_blocking(move || work(&worker, &id));
    let result = match tokio::time::timeout(within.saturating_sub(MARGIN), task).await {
        Err(_) => Err((format!("It took too long to {what}."), ReplyError::Other)),
        Ok(Err(e)) => Err((e.to_string(), ReplyError::Other)),
        Ok(Ok(Err(e))) => Err((e.to_string(), e.reply_code())),
        Ok(Ok(Ok(data))) => Ok(data),
    };
    let reply = match result {
        Ok(data) => Up::Reply {
            req,
            ok: true,
            data: Some(data),
            error: None,
            code: None,
        },
        Err((error, code)) => {
            let error = shared.redactor.text(&error).into_owned();
            tracing::warn!(session = %session_id, %error, "couldn't {what}");
            Up::Reply {
                req,
                ok: false,
                data: None,
                error: Some(error),
                code: Some(code),
            }
        }
    };
    let _ = shared.up.send(reply).await;
}

/// What a `session.push` asks for.
pub(crate) struct Push {
    pub(crate) repo: Option<String>,
    pub(crate) branch: Option<String>,
    pub(crate) message: String,
    /// Core's token for the repo, held for this push only.
    pub(crate) github: Option<GitHub>,
}

/// `session.push`. A push that worked is answered as such even when the branches can't be read
/// after it: Core then keeps the list it has.
pub(crate) async fn push(shared: Arc<Shared>, req: u64, session_id: SessionId, to: Push) {
    answer(
        shared,
        req,
        session_id,
        "push",
        PUSH_WITHIN,
        move |shared, id| {
            let job = format!("push-{req}");
            let held = crate::github::hold(&shared.dir, &job, to.github.as_ref()).map_err(|e| {
                crate::Error::Io {
                    path: crate::github::folder(&shared.dir, &job),
                    source: e,
                }
            })?;
            let exe = std::env::current_exe().unwrap_or_default();
            let env = crate::github::env(Some(&held.0), &exe);
            let (repo, branch) = (to.repo.as_deref(), to.branch.as_deref());
            let pushed = shared.workspace.push(id, repo, branch, &to.message, &env)?;
            let place = repo.map(|repo| format!(" in {repo}")).unwrap_or_default();
            shared.tell(
                id,
                format!(
                    "it pushed branch `{}`{place} and opened or updated its pull request on GitHub. \
                     Keep committing on that branch; the person pushes new commits from Ainkrad.",
                    pushed.branch
                ),
            );
            let line = format!("Pushed {}{place}", pushed.branch);
            shared.outbox.push(&SessionId::from(id.to_owned()), Update::Note { text: line });
            let branches = shared.workspace.branches(id).ok().inspect(|branches| {
                shared.said_branches(id, branches.clone());
            });
            let reply = PushReply {
                branch: pushed.branch,
                subject: pushed.subject,
                commits: pushed.commits,
                template: pushed.template,
                branches,
            };
            Ok(serde_json::to_value(reply).unwrap_or_default())
        },
    )
    .await;
}

/// `session.branch`.
pub(crate) async fn name(
    shared: Arc<Shared>,
    req: u64,
    session_id: SessionId,
    repo: Option<String>,
    name: String,
    from: Option<String>,
) {
    let what = "name the branch";
    answer(
        shared,
        req,
        session_id,
        what,
        REPLY_WITHIN,
        move |shared, id| {
            let workspace = &shared.workspace;
            workspace.name_branch(id, repo.as_deref(), &name, from.as_deref())?;
            let branches = workspace.branches(id)?;
            shared.said_branches(id, branches.clone());
            Ok(serde_json::to_value(branches).unwrap_or_default())
        },
    )
    .await;
}

/// `session.revert`.
pub(crate) async fn revert(
    shared: Arc<Shared>,
    req: u64,
    session_id: SessionId,
    repo: Option<String>,
    patch: String,
) {
    let what = "revert a hunk";
    answer(
        shared,
        req,
        session_id,
        what,
        REPLY_WITHIN,
        move |shared, id| {
            shared.workspace.revert(id, repo.as_deref(), &patch)?;
            Ok(json!({}))
        },
    )
    .await;
}

/// `session.rewind`.
pub(crate) async fn rewind(
    shared: Arc<Shared>,
    req: u64,
    session_id: SessionId,
    checkpoint: String,
) {
    let what = "rewind";
    answer(
        shared,
        req,
        session_id,
        what,
        REPLY_WITHIN,
        move |shared, id| {
            shared.workspace.rewind(id, &checkpoint)?;
            Ok(json!({}))
        },
    )
    .await;
}

/// `session.files`: paths are redacted like every row.
pub(crate) async fn files(shared: Arc<Shared>, req: u64, session_id: SessionId) {
    let what = "list the files";
    answer(shared, req, session_id, what, REPLY_WITHIN, |shared, id| {
        let files: Vec<String> = shared
            .workspace
            .files(id)?
            .iter()
            .map(|f| shared.redactor.text(f).into_owned())
            .collect();
        Ok(json!({ "files": files }))
    })
    .await;
}
