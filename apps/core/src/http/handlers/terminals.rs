use ainkrad_protocol::api::{self, MAX_CELLS, TerminalFolder};
use ainkrad_protocol::ids::{ProjectId, SessionId};
use ainkrad_protocol::link::term::Signal;
use axum::extract::ws::WebSocketUpgrade;
use axum::response::{IntoResponse, Response};
use laravel::http::sse::{Event, EventStream};
use laravel::prelude::*;
use laravel::validation::{Rule, Rules, ValidatesRequest, invalid};
use tokio::sync::{broadcast, oneshot};

use crate::http::errors::problem;
use crate::hub::Hub;
use crate::models::{Device, EndReason, Kind, TermState, Terminal};
use crate::terminals::{self, NewTerminal, Relay, attach};

#[laravel::input]
pub struct Open {
    #[validate(required, exists(Device::id, filter = Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null()).message("Pick a machine that is joined to this Core."))]
    runner_id: String,
    folder: FolderInput,
    /// 1 to [`MAX_CELLS`] (see `rules`).
    #[validate(required, min_value(1))]
    cols: u16,
    #[validate(required, min_value(1))]
    rows: u16,
    #[validate(max_length(100), not_regex(r"[\x00-\x1f\x7f]").message("A name can't hold control characters."))]
    title: Option<String>,
}

/// The size limit comes from the protocol's [`MAX_CELLS`]: `#[validate]` takes only literals.
impl ValidatesRequest for Open {
    async fn authorize(request: &Request) -> laravel::Result<bool> {
        request.authenticated().await
    }

    async fn rules(&self, _request: &Request, rules: Rules) -> laravel::Result<Rules> {
        Ok(rules
            .field("cols", [Rule::max_value(MAX_CELLS)])
            .field("rows", [Rule::max_value(MAX_CELLS)]))
    }
}

/// Local twins of the protocol's folder kinds and signals: validation needs the framework's
/// `Enum` derive, and the protocol crate doesn't depend on the framework.
#[laravel::input]
pub struct FolderInput {
    #[validate(required)]
    kind: FolderKind,
    #[validate(max_length(64))]
    id: Option<String>,
    #[validate(max_length(100))]
    repo: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum FolderKind {
    Home,
    Project,
    Session,
}

#[laravel::input]
#[validate(authenticated)]
pub struct Rename {
    #[validate(required, max_length(100), not_regex(r"[\x00-\x1f\x7f]").message("A name can't hold control characters."))]
    title: String,
}

#[laravel::input]
#[validate(authenticated)]
pub struct SendSignal {
    #[validate(required)]
    signal: SignalName,
}

/// The signals a person may send, as the contract spells them.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, Enum)]
pub enum SignalName {
    #[serde(rename = "INT")]
    Int,
    #[serde(rename = "TSTP")]
    Tstp,
    #[serde(rename = "CONT")]
    Cont,
    #[serde(rename = "KILL")]
    Kill,
}

#[laravel::query]
pub struct Offset {
    after: Option<u64>,
}

/// `GET /api/terminals`.
pub async fn index() -> laravel::Result<Json<Vec<api::Terminal>>> {
    Ok(Json(terminals::list().await?))
}

/// `POST /api/terminals`: opens a terminal on a machine.
pub async fn store(
    Valid(input): Valid<Open>,
) -> laravel::Result<(StatusCode, Json<api::Terminal>)> {
    let FolderInput { kind, id, repo } = input.folder;
    let folder = match kind {
        FolderKind::Home => TerminalFolder::Home,
        FolderKind::Project => match id.as_deref().and_then(ProjectId::parse) {
            Some(id) => TerminalFolder::Project { id, repo },
            None => invalid!("folder.id" => "Pick a project."),
        },
        FolderKind::Session => match id.as_deref().and_then(SessionId::parse) {
            Some(id) => TerminalFolder::Session { id, repo },
            None => invalid!("folder.id" => "Pick an AI Session."),
        },
    };
    let terminal = terminals::create(NewTerminal {
        runner_id: input.runner_id,
        folder,
        cols: input.cols,
        rows: input.rows,
        title: input
            .title
            .map(|t| t.trim().to_owned())
            .filter(|t| !t.is_empty()),
        exec: None,
        host_id: None,
    })
    .await?;
    Ok((StatusCode::CREATED, Json(terminals::show(&terminal).await?)))
}

/// `GET /api/terminals/{terminal}`.
pub async fn show(terminal: Terminal) -> laravel::Result<Json<api::Terminal>> {
    Ok(Json(terminals::show(&terminal).await?))
}

/// `PATCH /api/terminals/{terminal}`: renames it.
pub async fn update(
    mut terminal: Terminal,
    Valid(input): Valid<Rename>,
) -> laravel::Result<Json<api::Terminal>> {
    let title = input.title.trim().to_owned();
    if title.is_empty() {
        invalid!("title" => "Give the terminal a name.");
    }
    terminals::rename(&mut terminal, title).await?;
    Ok(Json(terminals::show(&terminal).await?))
}

/// `DELETE /api/terminals/{terminal}`: ends it; an ended one is removed.
pub async fn destroy(mut terminal: Terminal) -> laravel::Result<Response> {
    if terminal.state == TermState::Ended {
        terminals::remove(terminal).await?;
        return Ok(StatusCode::NO_CONTENT.into_response());
    }
    terminals::end(&mut terminal, EndReason::Ended).await?;
    Ok(axum::Json(terminals::show(&terminal).await?).into_response())
}

/// `POST /api/terminals/{terminal}/end-if-idle`: ends it only when its shell is idle now; the
/// state answered says which happened.
pub async fn end_if_idle(mut terminal: Terminal) -> laravel::Result<Json<api::Terminal>> {
    terminals::end_if_idle(&mut terminal).await?;
    Ok(Json(terminals::show(&terminal).await?))
}

/// `POST /api/terminals/{terminal}/signal`.
pub async fn signal(
    terminal: Terminal,
    Valid(input): Valid<SendSignal>,
) -> laravel::Result<StatusCode> {
    let signal = match input.signal {
        SignalName::Int => Signal::Int,
        SignalName::Tstp => Signal::Tstp,
        SignalName::Cont => Signal::Cont,
        SignalName::Kill => Signal::Kill,
    };
    terminals::signal(&terminal, signal).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `GET /api/terminals/lines`: live last lines as SSE; never stored, so no ids.
pub async fn lines() -> laravel::Result<EventStream> {
    let relay = laravel::resolve::<Relay>().await?;
    let (now, changes) = relay.lines();
    let stream = EventStream::channel(async move |sender| {
        for line in now {
            sender.send(Event::new("terminal.line", Json(line))).await?;
        }
        let mut changes = changes;
        loop {
            match changes.recv().await {
                Ok(line) => sender.send(Event::new("terminal.line", Json(line))).await?,
                // A reader that lags skips to the newest lines.
                Err(broadcast::error::RecvError::Lagged(_)) => {}
                Err(broadcast::error::RecvError::Closed) => return Ok(()),
            }
        }
    });
    Ok(stream.without_end_event())
}

/// `GET /api/terminals/{terminal}/attach?after=`: a viewer, as a WebSocket. The task is spawned
/// inside the request so it keeps the application's context, as the machine link does.
pub async fn attach(
    mut terminal: Terminal,
    Query(offset): Query<Offset>,
    upgrade: WebSocketUpgrade,
) -> laravel::Result<Response> {
    if terminal.state == TermState::Ended {
        return Err(problem(409, "This terminal has ended."));
    }
    let hub = laravel::resolve::<Hub>().await?;
    let relay = laravel::resolve::<Relay>().await?;
    if !hub.online(&terminal.runner_id) || !relay.is_live(&terminal.id) {
        return Err(problem(503, "That machine isn't connected."));
    }
    terminals::touch(&mut terminal).await?;
    let (socket_tx, socket_rx) = oneshot::channel();
    let (id, runner, after) = (terminal.id, terminal.runner_id, offset.after);
    laravel::task::spawn(async move {
        if let Ok(socket) = socket_rx.await {
            attach::serve(socket, id, runner, after).await;
        }
    });
    Ok(upgrade.on_upgrade(async move |socket| {
        let _ = socket_tx.send(socket);
    }))
}
