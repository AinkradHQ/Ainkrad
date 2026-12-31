//! What people do to a running session: `POST /api/sessions/{session}/<action>`. Each answers
//! 202; the result arrives as session updates.

use laravel::prelude::*;

use crate::models::Session;
use crate::session_actions;

#[laravel::input]
#[validate(authenticated)]
pub struct Prompt {
    #[validate(required, max_length(100000))]
    text: String,
    /// Images sent with it: `{type: "image", mime_type, data, name}`, checked by `session_actions::prompt`.
    attachments: Option<Vec<serde_json::Value>>,
    /// The parts of `text` that were pasted, not typed: a list of `[start, end)` in characters.
    #[validate(max_items(100))]
    pasted: Option<Vec<Vec<u64>>>,
    /// The sender saw everything outside `pasted` typed by the person.
    typed: Option<bool>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct Answer {
    #[validate(required, max_length(200))]
    ask_id: String,
    #[validate(required, max_length(200))]
    option_id: String,
}

#[laravel::input]
#[validate(authenticated)]
pub struct Config {
    #[validate(required, max_length(100))]
    id: String,
    #[validate(required, max_length(200))]
    value: String,
}

#[laravel::input]
#[validate(authenticated)]
pub struct Mode {
    #[validate(required, max_length(100))]
    mode: String,
}

pub async fn prompt(session: Session, Valid(input): Valid<Prompt>) -> laravel::Result<StatusCode> {
    let typed = input.typed.unwrap_or(false);
    crate::brain::prompts::keep(&session.id, &input.text, input.pasted.as_deref(), typed).await;
    session_actions::prompt(session, input.text, input.attachments.unwrap_or_default()).await?;
    Ok(StatusCode::ACCEPTED)
}

pub async fn answer(session: Session, Valid(input): Valid<Answer>) -> laravel::Result<StatusCode> {
    session_actions::answer(session, input.ask_id, input.option_id).await?;
    Ok(StatusCode::ACCEPTED)
}

pub async fn cancel(session: Session) -> laravel::Result<StatusCode> {
    session_actions::cancel(session).await?;
    Ok(StatusCode::ACCEPTED)
}

pub async fn mode(session: Session, Valid(input): Valid<Mode>) -> laravel::Result<StatusCode> {
    session_actions::set_mode(session, input.mode).await?;
    Ok(StatusCode::ACCEPTED)
}

pub async fn config(session: Session, Valid(input): Valid<Config>) -> laravel::Result<StatusCode> {
    session_actions::set_config(session, input.id, input.value).await?;
    Ok(StatusCode::ACCEPTED)
}

pub async fn end(session: Session) -> laravel::Result<StatusCode> {
    session_actions::end(session).await?;
    Ok(StatusCode::ACCEPTED)
}
