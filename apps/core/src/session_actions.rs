//! What people do to a running session: a prompt, an answer, a cancel, a mode, a setting, the
//! end. Each moves the session first and then tells its machine (see [`send_moved`]).

use ainkrad_protocol::api::{SessionState, Update};
use ainkrad_protocol::link::Down;
use laravel::db;
use laravel::model::update;

use crate::event_log;
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::Session;
use crate::session_state::{self, Action, Input, Snapshot};
use crate::session_updates;

/// Sends the user's next turn. The session counts as working at once, so a second prompt
/// can't slip in before the machine reports back.
pub async fn prompt(
    session: Session,
    text: String,
    attachments: Vec<serde_json::Value>,
) -> laravel::Result<()> {
    check(
        &session,
        Action::Prompt,
        "This session isn't waiting for a prompt.",
    )?;
    check_images(&attachments)?;
    let frame = Down::SessionPrompt {
        session_id: session.id.clone().into(),
        text,
        attachments: (!attachments.is_empty()).then_some(attachments),
    };
    send_moved(session, Input::Machine(&SessionState::Working, None), frame).await
}

/// The most images one prompt carries.
pub const MAX_IMAGES: usize = 4;
/// The most base64 text one image may be: base64 grows by a third, so 5 MB of image is about
/// 6.7 MB of text.
pub const MAX_IMAGE_BYTES: usize = 7_000_000;
/// The largest prompt body: every image at its largest, plus room for the text and the JSON.
pub const MAX_PROMPT_BODY: usize = MAX_IMAGES * MAX_IMAGE_BYTES + 2_000_000;

/// Images in a prompt: at most [`MAX_IMAGES`] PNG, JPEG, GIF or WebP files of up to 5 MB each.
fn check_images(attachments: &[serde_json::Value]) -> laravel::Result<()> {
    const TYPES: [&str; 4] = ["image/png", "image/jpeg", "image/gif", "image/webp"];
    if attachments.len() > MAX_IMAGES {
        return Err(problem(422, "Send at most four images at a time."));
    }
    for image in attachments {
        let typed = image["type"] == "image"
            && image["mime_type"]
                .as_str()
                .is_some_and(|mime| TYPES.contains(&mime));
        let data = image["data"].as_str().unwrap_or_default();
        if !typed || data.is_empty() {
            return Err(problem(
                422,
                "Only PNG, JPEG, GIF and WebP images can be sent.",
            ));
        }
        if data.len() > MAX_IMAGE_BYTES {
            return Err(problem(422, "Each image can be at most 5 MB."));
        }
    }
    Ok(())
}

/// Answers the open permission request.
pub async fn answer(session: Session, ask_id: String, option_id: String) -> laravel::Result<()> {
    check(
        &session,
        Action::Answer,
        "This session has no open question.",
    )?;
    let Some(ask) = session_state::pending(&session.pending_ask).filter(|ask| ask.ask_id == ask_id)
    else {
        return Err(problem(409, "That question isn't open any more."));
    };
    // The agent only knows its own options; any other would leave the turn hanging.
    if !ask
        .options
        .iter()
        .any(|option| option.option_id == option_id)
    {
        return Err(problem(422, "Pick one of the question's options."));
    }
    let row = Update::Answer {
        ask_id: ask_id.clone(),
        option_id: option_id.clone(),
    };
    let frame = Down::SessionAnswer {
        session_id: session.id.clone().into(),
        ask_id,
        option_id,
    };
    send_moved(session, Input::Row(&row), frame).await
}

/// Stops the current turn; the machine reports how it ended.
pub async fn cancel(session: Session) -> laravel::Result<()> {
    check(
        &session,
        Action::Cancel,
        "Nothing is running in this session.",
    )?;
    send(
        &session,
        Down::SessionCancel {
            session_id: session.id.clone().into(),
        },
    )
    .await
}

/// Switches the agent's mode.
pub async fn set_mode(mut session: Session, mode: String) -> laravel::Result<()> {
    check(&session, Action::Mode, "This session is over.")?;
    send(
        &session,
        Down::SessionMode {
            session_id: session.id.clone().into(),
            mode: mode.clone(),
        },
    )
    .await?;
    db::transaction(async |_| {
        update!(session { mode: Some(mode) }).await?;
        event_log::append("session.updated", &session.id, session.to_api()).await?;
        Ok(())
    })
    .await
}

/// Changes one of the agent's settings, like its model.
pub async fn set_config(session: Session, id: String, value: String) -> laravel::Result<()> {
    check(&session, Action::Mode, "This session is over.")?;
    send(
        &session,
        Down::SessionConfig {
            session_id: session.id.clone().into(),
            config_id: id,
            value,
        },
    )
    .await
}

/// Ends the session at once; the machine hears now, or on its next hello.
pub async fn end(session: Session) -> laravel::Result<()> {
    check(&session, Action::End, "This session already ended.")?;
    let (runner, id) = (session.runner_id.clone(), session.id.clone());
    moved(session, Input::Machine(&SessionState::Ended, None)).await?;
    let hub = laravel::resolve::<Hub>().await?;
    hub.send(
        &runner,
        Down::SessionEnd {
            session_id: id.into(),
        },
    )
    .await;
    Ok(())
}

/// 409 with `message` unless `action` makes sense in the session's state.
pub(crate) fn check(
    session: &Session,
    action: Action,
    message: &'static str,
) -> laravel::Result<()> {
    if session_state::allows(session.state, action) {
        Ok(())
    } else {
        Err(problem(409, message))
    }
}

async fn send(session: &Session, frame: Down) -> laravel::Result<()> {
    let hub = laravel::resolve::<Hub>().await?;
    if hub.send(&session.runner_id, frame).await {
        Ok(())
    } else {
        Err(problem(503, "That machine isn't connected."))
    }
}

/// Moves the session, then sends the frame. In that order: a fast machine's answer is applied
/// after the move, never overwritten by it. If the send fails, the move is undone.
async fn send_moved(mut session: Session, input: Input<'_>, frame: Down) -> laravel::Result<()> {
    let hub = laravel::resolve::<Hub>().await?;
    if !hub.online(&session.runner_id) {
        return Err(problem(503, "That machine isn't connected."));
    }
    let before = Snapshot::of(&session);
    let mut after = before.clone();
    if session_state::apply(&mut after, input) {
        db::transaction(async |_| session_updates::save(&mut session, after).await).await?;
    }
    if hub.send(&session.runner_id, frame).await {
        return Ok(());
    }
    if Snapshot::of(&session) != before {
        db::transaction(async |_| session_updates::save(&mut session, before).await).await?;
    }
    Err(problem(503, "That machine isn't connected."))
}

async fn moved(mut session: Session, input: Input<'_>) -> laravel::Result<()> {
    let mut snapshot = Snapshot::of(&session);
    if session_state::apply(&mut snapshot, input) {
        db::transaction(async |_| session_updates::save(&mut session, snapshot).await).await?;
    }
    Ok(())
}
