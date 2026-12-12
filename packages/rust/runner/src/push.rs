//! `session.push`: commits what the session changed and pushes its branch, so Core can open a
//! pull request from it. Answered with a `reply {branch}`.

use std::sync::Arc;
use std::time::Duration;

use ainkrad_protocol::ids::SessionId;
use ainkrad_protocol::link::Up;
use serde_json::json;

use crate::session::Shared;

/// Core waits a minute for a push; answer before it gives up.
const WITHIN: Duration = Duration::from_secs(55);

pub(crate) async fn reply(shared: Arc<Shared>, req: u64, session_id: SessionId, message: String) {
    let work = Arc::clone(&shared);
    let id = session_id.to_string();
    let pushing = tokio::task::spawn_blocking(move || {
        let exe = std::env::current_exe().unwrap_or_default();
        let env = crate::github::env(&work.dir, &exe);
        work.workspace.push(&id, &message, &env)
    });
    let result = match tokio::time::timeout(WITHIN, pushing).await {
        Err(_) => Err("The push took too long.".to_owned()),
        Ok(Err(e)) => Err(e.to_string()),
        Ok(Ok(pushed)) => pushed.map_err(|e| e.to_string()),
    };
    let reply = match result {
        Ok(branch) => Up::Reply {
            req,
            ok: true,
            data: Some(json!({ "branch": branch })),
            error: None,
        },
        Err(error) => {
            let error = shared.redactor.text(&error).into_owned();
            tracing::warn!(session = %session_id, %error, "couldn't push");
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
