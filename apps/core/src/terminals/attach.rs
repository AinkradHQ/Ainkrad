//! One attached viewer: `GET /api/terminals/{id}/attach?after=` as a WebSocket (framing in
//! `ainkrad_protocol::api::terminal`). Input is capped per frame and paced per second; the
//! last viewer that typed or claimed sets the size.

use std::time::Duration;

use ainkrad_protocol::api::{
    AttachControl, AttachEvent, CLOSE_BEHIND, MAX_CELLS, MAX_INPUT_FRAME, MAX_INPUT_RATE,
    output_frame,
};
use ainkrad_protocol::link::Down;
use ainkrad_protocol::link::term::{Attach, Input, Resize};
use axum::extract::ws::{CloseFrame, Message, WebSocket};
use laravel::container::Inject;
use tokio::sync::mpsc;
use tokio::time::{Instant, sleep};

use super::relay::Out;
use crate::hub::Hub;
use crate::terminals::Relay;

/// Close code for a frame above [`MAX_INPUT_FRAME`].
const TOO_BIG: u16 = 1009;

/// Serves a viewer of terminal `id` on `runner` until either side ends.
pub async fn serve(mut socket: WebSocket, id: String, runner: String, after: Option<u64>) {
    let (Ok(hub), Ok(relay)) = (
        laravel::resolve::<Hub>().await,
        laravel::resolve::<Relay>().await,
    ) else {
        return;
    };
    let Some((viewer, mut queue)) = relay.join(&id, after) else {
        close(&mut socket, 1000, "This terminal has ended.").await;
        return;
    };
    let attach = Down::TermAttach(Attach {
        term_id: id.clone().into(),
        viewer,
        after,
    });
    if !hub.send(&runner, attach).await {
        relay.leave(&id, viewer);
        close(
            &mut socket,
            ainkrad_protocol::api::CLOSE_OFFLINE,
            "The machine is offline.",
        )
        .await;
        return;
    }
    // Input goes through its own task, in order, so waiting for its turn under the rate cap or
    // for the machine's link never stops this loop from forwarding output: a viewer that pastes
    // while output floods in would otherwise fall behind its own queue and be dropped. While that
    // task is busy and its few frames are queued, the socket isn't read, so TCP holds a fast
    // sender back.
    let (typed, typing) = mpsc::channel(TYPED_AHEAD);
    let input = (hub.clone(), relay.clone());
    let feeder = tokio::spawn(feed(typing, input, id.clone(), runner.clone(), viewer));
    let mut waiting: Option<Typed> = None;
    loop {
        tokio::select! {
            out = queue.recv() => {
                let sent = match out {
                    Some(Out::Data(offset, data)) => {
                        socket.send(Message::binary(output_frame(offset, &data))).await
                    }
                    Some(Out::Event(event)) => text(&mut socket, &event).await,
                    Some(Out::Size { cols, rows, by }) => {
                        let mine = by == Some(viewer);
                        text(&mut socket, &AttachEvent::Size { cols, rows, mine }).await
                    }
                    Some(Out::End(exit)) => {
                        if !matches!(exit, AttachEvent::Unknown) {
                            let _ = text(&mut socket, &exit).await;
                        }
                        close(&mut socket, 1000, "The terminal ended.").await;
                        break;
                    }
                    Some(Out::Gone(code, reason)) => {
                        close(&mut socket, code, reason).await;
                        break;
                    }
                    None => {
                        close(&mut socket, CLOSE_BEHIND, "Fell behind: attach again with after.").await;
                        break;
                    }
                };
                if sent.is_err() {
                    break;
                }
            }
            // A frame read waits here until the input task has room; until then the socket isn't
            // read (TCP holds the sender back) while output keeps flowing.
            permit = typed.reserve(), if waiting.is_some() => {
                if let (Ok(permit), Some(input)) = (permit, waiting.take()) {
                    permit.send(input);
                }
            }
            frame = socket.recv(), if waiting.is_none() => match frame {
                Some(Ok(Message::Binary(data))) => {
                    if data.is_empty() {
                        continue;
                    }
                    if data.len() > MAX_INPUT_FRAME {
                        let said = format!("Input frames hold {} KiB at most.", MAX_INPUT_FRAME / 1024);
                        close(&mut socket, TOO_BIG, &said).await;
                        break;
                    }
                    waiting = Some(Typed::Bytes(data));
                }
                Some(Ok(Message::Text(frame))) => {
                    if let Ok(control) = serde_json::from_str::<AttachControl>(&frame) {
                        waiting = Some(Typed::Control(control));
                    }
                }
                Some(Ok(Message::Close(_)) | Err(_)) | None => break,
                Some(Ok(_)) => {}
            },
        }
    }
    // Input Core has taken is still typed after the viewer goes (dropped for falling behind, or
    // closed): its task ends once its queue is empty.
    drop(typed);
    drop(feeder);
    if let Some(size) = relay.leave(&id, viewer) {
        hub.send(&runner, resize(&id, size)).await;
    }
}

/// How many input frames may wait for the input task before the socket stops being read.
const TYPED_AHEAD: usize = 8;

/// What a viewer sent, for the input task.
enum Typed {
    Bytes(axum::body::Bytes),
    Control(AttachControl),
}

/// Types a viewer's input into its terminal, in order and paced to [`MAX_INPUT_RATE`], and
/// applies its resizes and claims. Takes Core's services from the request: the framework's
/// `resolve` only works on the request's own task.
async fn feed(
    mut typing: mpsc::Receiver<Typed>,
    (hub, relay): (Inject<Hub>, Inject<Relay>),
    id: String,
    runner: String,
    viewer: u64,
) {
    let mut pace = Pace::new();
    while let Some(typed) = typing.recv().await {
        match typed {
            Typed::Bytes(data) => {
                sleep(pace.wait(data.len())).await;
                type_in(&hub, &relay, &id, &runner, viewer, data.to_vec()).await;
            }
            Typed::Control(control) => {
                let size = match control {
                    AttachControl::Resize { cols, rows }
                        if (1..=MAX_CELLS).contains(&cols) && (1..=MAX_CELLS).contains(&rows) =>
                    {
                        relay.resize(&id, viewer, (cols, rows))
                    }
                    AttachControl::Claim => relay.claim(&id, viewer),
                    _ => None,
                };
                if let Some(size) = size {
                    hub.send(&runner, resize(&id, size)).await;
                }
            }
        }
    }
}

/// Typed bytes go to the machine; typing makes this viewer set the size.
async fn type_in(hub: &Hub, relay: &Relay, id: &str, runner: &str, viewer: u64, data: Vec<u8>) {
    if let Some(size) = relay.typed(id, viewer) {
        hub.send(runner, resize(id, size)).await;
    }
    let input = Down::TermInput(Input {
        term_id: id.to_owned().into(),
        data,
    });
    hub.send(runner, input).await;
}

fn resize(id: &str, (cols, rows): (u16, u16)) -> Down {
    Down::TermResize(Resize {
        term_id: id.to_owned().into(),
        cols,
        rows,
    })
}

async fn text(socket: &mut WebSocket, event: &AttachEvent) -> Result<(), axum::Error> {
    let json = serde_json::to_string(event).map_err(axum::Error::new)?;
    socket.send(Message::text(json)).await
}

async fn close(socket: &mut WebSocket, code: u16, reason: &str) {
    let frame = CloseFrame {
        code,
        reason: reason.into(),
    };
    let _ = socket.send(Message::Close(Some(frame))).await;
}

/// [`MAX_INPUT_RATE`] bytes a second, a second's worth at most in a burst.
struct Pace {
    budget: f64,
    at: Instant,
}

impl Pace {
    fn new() -> Self {
        Self {
            budget: MAX_INPUT_RATE as f64,
            at: Instant::now(),
        }
    }

    /// How long to wait before sending `bytes` more.
    fn wait(&mut self, bytes: usize) -> Duration {
        let rate = MAX_INPUT_RATE as f64;
        let now = Instant::now();
        self.budget = (self.budget + now.duration_since(self.at).as_secs_f64() * rate).min(rate);
        self.at = now;
        self.budget -= bytes as f64;
        Duration::from_secs_f64((-self.budget).max(0.0) / rate)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn input_is_paced_past_a_second_of_budget() {
        let mut pace = Pace::new();
        assert_eq!(pace.wait(MAX_INPUT_RATE), Duration::ZERO);
        let wait = pace.wait(MAX_INPUT_RATE / 2);
        assert!(
            wait > Duration::from_millis(400) && wait <= Duration::from_millis(500),
            "{wait:?}"
        );
    }
}
