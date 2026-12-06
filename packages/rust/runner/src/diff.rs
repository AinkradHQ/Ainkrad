//! `session.diff`: what the session changed since it branched, computed in its worktree and
//! answered with a `reply {files}`. Paths and patches are redacted like every row, since a diff
//! can show a secrets file the agent wrote.

use std::sync::Arc;
use std::time::Duration;

use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::Up;
use serde_json::json;

use crate::session::Shared;

/// Core gives up after 10 s; answer before it does.
const WITHIN: Duration = Duration::from_secs(9);

pub(crate) async fn reply(shared: Arc<Shared>, req: u64, session_id: SessionId) {
    let reply = match compute(&shared, &session_id).await {
        Ok(files) => Up::Reply {
            req,
            ok: true,
            data: Some(json!({ "files": files })),
            error: None,
        },
        Err(error) => {
            tracing::warn!(session = %session_id, %error, "couldn't compute a diff");
            Up::Reply {
                req,
                ok: false,
                data: None,
                error: Some(error),
            }
        }
    };
    let _ = shared.up.send(reply).await;
}

async fn compute(
    shared: &Arc<Shared>,
    session_id: &SessionId,
) -> Result<Vec<crate::workspace::FileDiff>, String> {
    let meta = shared
        .outbox
        .meta(session_id)
        .ok_or_else(|| "This machine has no such session.".to_owned())?;
    let work = Arc::clone(shared);
    let id = session_id.to_string();
    let computing = tokio::task::spawn_blocking(move || work.workspace.diff(&id, &meta.base));
    let mut files = tokio::time::timeout(WITHIN, computing)
        .await
        .map_err(|_| "The diff took too long.".to_owned())?
        .map_err(|e| e.to_string())?
        .map_err(|e| e.to_string())?;
    for file in &mut files {
        file.path = shared.redactor.text(&file.path).into_owned();
        file.patch = shared.redactor.text(&file.patch).into_owned();
    }
    Ok(files)
}
