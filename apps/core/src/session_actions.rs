//! What people do to a running session: a prompt, an answer, a cancel, a mode, a setting, the
//! end. Each moves the session first and then tells its machine (see [`send_moved`]).

use ainkrad_protocol::api::{Ask, SessionState, Update};
use ainkrad_protocol::link::Down;
use laravel::db;
use laravel::model::update;

use crate::brain::remind;
use crate::decisions::permission;
use crate::event_log;
use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::{Session, State};
use crate::session_state::{self, Action, Input, Snapshot};
use crate::session_updates;

/// Sends the user's next turn. The session counts as working at once, so a second prompt
/// can't slip in before the machine reports back.
pub async fn prompt(
    mut session: Session,
    text: String,
    attachments: Vec<serde_json::Value>,
) -> laravel::Result<()> {
    const WAITING: &str = "This session isn't waiting for a prompt.";
    check(&session, Action::Prompt, WAITING)?;
    check_images(&attachments)?;
    // The memories that bear on it, for the agent to hear at the start of the turn. Not for a
    // machine that is away: the prompt is refused below, and should be at once.
    let hub = laravel::resolve::<Hub>().await?;
    if hub.online(&session.runner_id) {
        let picked = remind::pick(&session, &text).await;
        // The pick may have taken seconds, whatever came of it: a session that ended or took
        // another prompt meanwhile refuses this one, as it would have at first.
        session = Session::find(&session.id)
            .await?
            .ok_or_else(|| problem(404, "Session not found."))?;
        check(&session, Action::Prompt, WAITING)?;
        if let Some(picked) = picked {
            let tell = Down::SessionTell {
                session_id: session.id.clone().into(),
                text: picked.text.clone(),
            };
            if hub.send(&session.runner_id, tell).await {
                remind::told(&session.id, &picked).await;
            }
        }
    }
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

/// The person answers the open permission request.
pub async fn answer(session: Session, ask_id: String, option_id: String) -> laravel::Result<()> {
    let (id, ask) = (
        session.id.clone(),
        session_state::pending(&session.pending_ask),
    );
    // Before the agent goes on: what it reads next may ask for an edit at once.
    if (ask.as_ref())
        .is_some_and(|ask| ask.ask_id == ask_id && permission::lets_in(ask, &option_id))
    {
        permission::took_in(&id).await?;
    }
    reply(session, ask_id, option_id.clone()).await?;
    if let Some(ask) = ask {
        permission::answered(&id, &ask, &option_id).await;
    }
    Ok(())
}

/// Sends the answer to the open permission request.
pub async fn reply(session: Session, ask_id: String, option_id: String) -> laravel::Result<()> {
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
    let hub = laravel::resolve::<Hub>().await?;
    if !hub.online(&session.runner_id) {
        return Err(problem(503, "That machine isn't connected."));
    }
    // Checked again under the session's lock, so an automatic answer and a person's can't both
    // go out: the second finds the question answered.
    let (mut fresh, before) = db::transaction(async |_| {
        let mut fresh = session_updates::locked(&session.id).await?;
        let open = fresh.state == State::Asking
            && session_state::pending_ask_id(&fresh.pending_ask).as_deref() == Some(&ask_id);
        if !open {
            return Err(problem(409, "That question isn't open any more."));
        }
        let before = Snapshot::of(&fresh);
        let mut after = before.clone();
        session_state::apply(&mut after, Input::Row(&row));
        session_updates::save(&mut fresh, after).await?;
        Ok((fresh, before))
    })
    .await?;
    let frame = Down::SessionAnswer {
        session_id: fresh.id.clone().into(),
        ask_id,
        option_id,
    };
    if hub.send(&fresh.runner_id, frame).await {
        return Ok(());
    }
    db::transaction(async |_| session_updates::save(&mut fresh, before).await).await?;
    Err(problem(503, "That machine isn't connected."))
}

/// Answers the open ask at once with its `allow_once` option, as a person would, when the
/// session allows its tool's kind. An ask that just came in (`new`) and isn't allowed that way
/// is decided about ([`permission`]): for a person who is away it may be answered too. Other
/// asks stay open.
pub async fn answer_if_allowed(session: Session, new: bool) -> laravel::Result<()> {
    if session.state != State::Asking {
        return Ok(());
    }
    let Some(ask) = session_state::pending(&session.pending_ask) else {
        return Ok(());
    };
    let id = session.id.clone();
    if let Some(option) = allowed_option(&session.allow.0, &ask) {
        if permission::takes_in(&ask) {
            permission::took_in(&id).await?;
        }
        return reply(session, ask.ask_id, option).await;
    }
    let picked = match new {
        true => permission::pick(&session, &ask).await,
        false => None,
    };
    let Some(option) = picked else {
        return Ok(());
    };
    let sent = reply(session, ask.ask_id.clone(), option).await;
    if sent.is_err() {
        permission::unsent(&id, &ask.ask_id).await;
    }
    sent
}

/// The ask's `allow_once` option, if its tool call's kind is in one of the lanes in `allow`.
fn allowed_option(allow: &[String], ask: &Ask) -> Option<String> {
    let lane = match ask.tool_call["kind"].as_str()? {
        "read" | "search" | "fetch" => "read",
        "edit" | "delete" | "move" => "edit",
        "execute" => "execute",
        _ => return None,
    };
    allow.iter().any(|allowed| allowed == lane).then_some(())?;
    let once = ask
        .options
        .iter()
        .find(|option| option.kind == "allow_once")?;
    Some(once.option_id.clone())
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

/// Changes one of the agent's settings, like its model. A model the person sets is theirs:
/// Core keeps it for the session, and Auto never moves it.
pub async fn set_config(session: Session, id: String, value: String) -> laravel::Result<()> {
    check(&session, Action::Mode, "This session is over.")?;
    let theirs = (id == "model").then(|| value.clone());
    let frame = Down::SessionConfig {
        session_id: session.id.clone().into(),
        config_id: id,
        value,
        note: None,
    };
    let Some(model) = theirs else {
        return send(&session, frame).await;
    };
    // Kept and sent with the session held, as Auto moves a stuck one: whichever comes second
    // sees the other, so Auto never sends its model after theirs.
    db::transaction(async |_| {
        let mut held = session_updates::locked(&session.id).await?;
        check(&held, Action::Mode, "This session is over.")?;
        update!(held {
            model: Some(model),
            model_pinned: true,
        })
        .await?;
        // The apps hear that it left Auto.
        event_log::append("session.updated", &held.id, held.to_api()).await?;
        // Without waiting for room in the machine's queue: its link may be waiting for this session.
        let hub = laravel::resolve::<Hub>().await?;
        match hub.try_send(&held.runner_id, frame) {
            true => Ok(()),
            false => Err(problem(503, "That machine isn't connected.")),
        }
    })
    .await
}

/// Ends the session at once; the machine hears now, or on its next hello.
pub async fn end(session: Session) -> laravel::Result<()> {
    check(&session, Action::End, "This session already ended.")?;
    let (runner, id) = (session.runner_id.clone(), session.id.clone());
    moved(session, Input::Machine(&SessionState::Ended, None)).await?;
    // Ended before the person answered about it: nobody is asked any more.
    crate::decisions::close(&id).await?;
    // An answer saved just before may have given it another machine: that one hears.
    let runner = Session::find(&id)
        .await?
        .map_or(runner, |session| session.runner_id);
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

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    #[test]
    fn only_an_allowed_kind_with_an_allow_once_option_is_answered() {
        let ask = |kind: &str, options: serde_json::Value| -> Ask {
            serde_json::from_value(serde_json::json!({ "ask_id": "a1",
                "tool_call": { "kind": kind }, "options": options }))
            .unwrap()
        };
        let both = serde_json::json!([{ "option_id": "always", "name": "Always", "kind": "allow_always" },
            { "option_id": "once", "name": "Allow", "kind": "allow_once" }]);
        let allow = ["read".to_owned(), "edit".to_owned()];
        assert_eq!(
            allowed_option(&allow, &ask("edit", both.clone())),
            Some("once".into())
        );
        assert_eq!(allowed_option(&allow, &ask("execute", both.clone())), None);
        // Each lane covers its kinds; thinking and anything unknown always ask.
        for kind in ["search", "fetch", "delete", "move"] {
            assert_eq!(
                allowed_option(&allow, &ask(kind, both.clone())),
                Some("once".into()),
                "{kind}"
            );
        }
        let all = ["read".to_owned(), "edit".to_owned(), "execute".to_owned()];
        assert_eq!(
            allowed_option(&all, &ask("execute", both.clone())),
            Some("once".into())
        );
        for kind in ["think", "switch_mode", "other"] {
            assert_eq!(
                allowed_option(&all, &ask(kind, both.clone())),
                None,
                "{kind}"
            );
        }
        assert_eq!(allowed_option(&[], &ask("edit", both)), None);
        let no_once =
            serde_json::json!([{ "option_id": "no", "name": "Reject", "kind": "reject_once" }]);
        assert_eq!(allowed_option(&allow, &ask("read", no_once)), None);
    }
}
