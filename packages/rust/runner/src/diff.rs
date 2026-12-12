//! `session.diff`: what the session changed since it branched, computed in its worktree and
//! answered with a `reply {files}`. It works for as long as the worktree does, ended sessions
//! included. Paths and patches are redacted like every row, since a diff
//! can show a secrets file the agent wrote.

use std::sync::Arc;

use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::REPLY_WITHIN;
use serde_json::json;

use crate::session::Shared;

/// Answers one `session.diff`.
pub(crate) async fn reply(
    shared: Arc<Shared>,
    req: u64,
    session_id: SessionId,
    repo: Option<String>,
) {
    let what = "compute a diff";
    crate::requests::answer(
        shared,
        req,
        session_id,
        what,
        REPLY_WITHIN,
        move |shared, id| {
            let mut files = shared.workspace.diff(id, repo.as_deref())?;
            for file in &mut files {
                file.path = shared.redactor.text(&file.path).into_owned();
                file.patch = shared.redactor.text(&file.patch).into_owned();
            }
            Ok(json!({ "files": files }))
        },
    )
    .await;
}
