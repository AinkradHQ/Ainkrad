//! Changes to a session's branch that Core asks for: `session.push` commits what the session
//! changed and pushes its branch, so Core can open a pull request from it (`reply {branch}`);
//! `session.revert` takes one hunk back and `session.rewind` puts the files back as a checkpoint
//! holds them (`reply {}`); `session.files` lists its files for `@`
//! mentions (`reply {files}`).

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

pub(crate) async fn revert(shared: Arc<Shared>, req: u64, session_id: SessionId, patch: String) {
    let work = Arc::clone(&shared);
    let id = session_id.to_string();
    let reverting = tokio::task::spawn_blocking(move || work.workspace.revert(&id, &patch));
    let result = match reverting.await {
        Err(e) => Err(e.to_string()),
        Ok(done) => done.map_err(|e| e.to_string()),
    };
    let reply = match result {
        Ok(()) => Up::Reply {
            req,
            ok: true,
            data: Some(json!({})),
            error: None,
        },
        Err(error) => {
            let error = shared.redactor.text(&error).into_owned();
            tracing::warn!(session = %session_id, %error, "couldn't revert a hunk");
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

pub(crate) async fn files(shared: Arc<Shared>, req: u64, session_id: SessionId) {
    let work = Arc::clone(&shared);
    let id = session_id.to_string();
    let listing = tokio::task::spawn_blocking(move || work.workspace.files(&id));
    let reply = match listing
        .await
        .map_err(|e| e.to_string())
        .and_then(|r| r.map_err(|e| e.to_string()))
    {
        Ok(files) => {
            let files: Vec<String> = files
                .into_iter()
                .map(|f| shared.redactor.text(&f).into_owned())
                .collect();
            Up::Reply {
                req,
                ok: true,
                data: Some(json!({ "files": files })),
                error: None,
            }
        }
        Err(error) => Up::Reply {
            req,
            ok: false,
            data: None,
            error: Some(shared.redactor.text(&error).into_owned()),
        },
    };
    let _ = shared.up.send(reply).await;
}

pub(crate) async fn rewind(
    shared: Arc<Shared>,
    req: u64,
    session_id: SessionId,
    checkpoint: String,
) {
    let work = Arc::clone(&shared);
    let id = session_id.to_string();
    let rewinding = tokio::task::spawn_blocking(move || work.workspace.rewind(&id, &checkpoint));
    let result = match rewinding.await {
        Err(e) => Err(e.to_string()),
        Ok(done) => done.map_err(|e| e.to_string()),
    };
    let reply = match result {
        Ok(()) => Up::Reply {
            req,
            ok: true,
            data: Some(json!({})),
            error: None,
        },
        Err(error) => Up::Reply {
            req,
            ok: false,
            data: None,
            error: Some(shared.redactor.text(&error).into_owned()),
        },
    };
    let _ = shared.up.send(reply).await;
}
