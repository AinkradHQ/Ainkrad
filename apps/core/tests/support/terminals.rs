//! Shared by the terminal tests: Core on a real port, a machine (its real link and terminals,
//! `/bin/sh` as the shell) and viewers on the attach WebSocket.
#![allow(clippy::unwrap_used, clippy::expect_used, dead_code)]

use std::time::Duration;

use ainkrad_protocol::api::read_output_frame;
use ainkrad_protocol::link::Up;
use ainkrad_runner::link::{self, Backoff};
use ainkrad_runner::state::Credentials;
use ainkrad_runner::terminal::Terminals;
use futures_util::{SinkExt, StreamExt};
use laravel::testing::prelude::*;
use serde_json::Value;
use tokio::sync::mpsc;
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

const FAST: Backoff = Backoff {
    min: Duration::from_millis(20),
    max: Duration::from_millis(100),
};

pub type Ws =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

pub async fn paired(app: &Application, kind: app::models::Kind) -> (String, String) {
    let code = app::pairing::issue_code(kind, None).await.unwrap().0;
    let kind = if kind == app::models::Kind::App {
        "app"
    } else {
        "runner"
    };
    let json = app
        .post("/api/pair/claim")
        .json(json!({ "code": code, "name": "Box", "kind": kind, "platform": "linux-x64" }))
        .await
        .json();
    (
        json["token"].as_str().unwrap().into(),
        json["device"]["id"].as_str().unwrap().into(),
    )
}

pub async fn serve(app: &Application) -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    let router = app.clone().into_router();
    laravel::task::spawn(async move { axum::serve(listener, router).await.unwrap() });
    address
}

/// A machine: its real link and terminals. Dropping the handle's task takes the link down.
pub fn machine(
    core_url: &str,
    runner_id: &str,
    token: &str,
) -> (Terminals, tokio::task::JoinHandle<()>) {
    machine_with(core_url, runner_id, token, Duration::from_secs(180))
}

/// As [`machine`], failing an open whose folder takes longer than `open_within`.
pub fn machine_with(
    core_url: &str,
    runner_id: &str,
    token: &str,
    open_within: Duration,
) -> (Terminals, tokio::task::JoinHandle<()>) {
    machine_from(core_url, runner_id, token, |to_core| {
        Terminals::new(&std::env::temp_dir(), "/bin/sh".into(), to_core).opening_within(open_within)
    })
}

/// A machine whose terminals `make` builds, from the channel their frames go to Core on. Its
/// other frames (`host.check`) are answered as the machine does.
pub fn machine_from(
    core_url: &str,
    runner_id: &str,
    token: &str,
    make: impl FnOnce(mpsc::Sender<Up>) -> Terminals,
) -> (Terminals, tokio::task::JoinHandle<()>) {
    let credentials = Credentials {
        core_url: core_url.into(),
        device_id: runner_id.to_owned().into(),
        token: token.into(),
        fingerprint: None,
    };
    let (down, mut from_core) = mpsc::channel::<ainkrad_protocol::link::Down>(64);
    let (to_core, up) = mpsc::channel(256);
    let terminals = make(to_core.clone());
    let (marks, handles) = (terminals.clone(), terminals.clone());
    let task = laravel::task::spawn(async move {
        let frames = laravel::task::spawn(async move {
            while let Some(frame) = from_core.recv().await {
                if let ainkrad_protocol::link::Down::HostCheck { req, host, port } = frame {
                    let reply = ainkrad_runner::hosts::check(req, &host, port).await;
                    let _ = to_core.send(reply).await;
                } else if let ainkrad_protocol::link::Down::HostKeys {
                    req,
                    host,
                    port,
                    trust,
                } = frame
                {
                    let reply = ainkrad_runner::hosts::keys(req, &host, port, &trust).await;
                    let _ = to_core.send(reply).await;
                } else if frame.is_term() {
                    handles.handle(frame);
                }
            }
        });
        let hello = move || Up::Hello {
            version: "9.9.9".into(),
            platform: "linux-arm64".into(),
            agents: vec![],
            sessions: vec![],
            slots: None,
            memory_mb: None,
            tools: None,
            renews_github: None,
            terminals: marks.marks(),
            api: None,
            update: None,
        };
        let _ = link::run(&credentials, hello, down, up, FAST).await;
        frames.abort();
    });
    (terminals, task)
}

pub async fn until(what: &str, mut check: impl AsyncFnMut() -> bool) {
    for _ in 0..200 {
        if check().await {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("never: {what}");
}

/// One attached viewer, keeping what it got in order.
pub struct Viewer {
    pub ws: Ws,
    /// Output bytes, from `start`.
    pub out: Vec<u8>,
    pub start: u64,
    /// `size`, `reset`, `live`, `exit` and `data`, in arrival order.
    pub seen: Vec<String>,
    pub texts: Vec<Value>,
    pub closed: Option<u16>,
}

impl Viewer {
    pub async fn attach(core_url: &str, token: &str, id: &str, after: Option<u64>) -> Self {
        let query = after.map(|a| format!("?after={a}")).unwrap_or_default();
        let url = format!(
            "{}/api/terminals/{id}/attach{query}",
            core_url.replacen("http", "ws", 1)
        );
        let mut request = url.into_client_request().unwrap();
        let bearer = format!("Bearer {token}").parse().unwrap();
        request.headers_mut().insert("authorization", bearer);
        let ws = tokio_tungstenite::connect_async(request).await.unwrap().0;
        let start = after.unwrap_or(0);
        Self {
            ws,
            out: vec![],
            start,
            seen: vec![],
            texts: vec![],
            closed: None,
        }
    }

    pub fn end(&self) -> u64 {
        self.start + self.out.len() as u64
    }

    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.out).into_owned()
    }

    /// Takes the next frame. Fails at once on a closed socket (a loop waiting for a frame that
    /// can no longer come would spin), and after 10 s without one.
    pub async fn step(&mut self) {
        assert!(
            self.closed.is_none(),
            "the socket closed ({:?}); seen: {:?}",
            self.closed,
            self.seen
        );
        let frame = timeout(Duration::from_secs(10), self.ws.next())
            .await
            .expect("a frame in 10 s");
        self.take(frame);
    }

    /// Sends `frames` as typed input while taking what arrives, as a real client does: a client
    /// that only writes stops reading, and once its socket's buffer is full Core, held back by
    /// the input cap, stops reading too, and neither side moves (small Linux buffers show it).
    pub async fn type_while_reading(&mut self, frames: Vec<Vec<u8>>) {
        let mut arrived = Vec::new();
        {
            let (mut tx, mut rx) = StreamExt::split(&mut self.ws);
            let send = async {
                for frame in frames {
                    tx.send(Message::binary(frame)).await.unwrap();
                }
            };
            tokio::pin!(send);
            let read = async {
                loop {
                    tokio::select! {
                        () = &mut send => break,
                        frame = rx.next() => {
                            let done = frame.is_none();
                            arrived.push(frame);
                            if done { break; }
                        }
                    }
                }
            };
            timeout(Duration::from_secs(60), read)
                .await
                .expect("the input sent within 60 s");
        }
        for frame in arrived {
            self.take(frame);
        }
    }

    /// Records one frame from the socket.
    fn take(&mut self, frame: Option<Result<Message, tokio_tungstenite::tungstenite::Error>>) {
        match frame {
            Some(Ok(Message::Binary(frame))) => {
                let (offset, data) = read_output_frame(&frame).unwrap();
                assert_eq!(offset, self.end(), "output is whole and in order");
                self.out.extend_from_slice(data);
                self.seen.push("data".into());
            }
            Some(Ok(Message::Text(text))) => {
                let value: Value = serde_json::from_str(&text).unwrap();
                if value["t"] == "reset" {
                    self.start = value["offset"].as_u64().unwrap();
                    self.out.clear();
                }
                if value["t"] == "live" {
                    assert_eq!(
                        value["offset"].as_u64().unwrap(),
                        self.end(),
                        "live starts where replay ended"
                    );
                }
                self.seen.push(value["t"].as_str().unwrap().into());
                self.texts.push(value);
            }
            Some(Ok(Message::Close(frame))) => {
                self.closed = Some(frame.map_or(1005, |f| f.code.into()))
            }
            None | Some(Err(_)) => self.closed = Some(1006),
            Some(Ok(_)) => {}
        }
    }

    /// Takes frames until the output holds `needle`; fails after 30 s. Each frame's new bytes
    /// are searched once, not the whole output again: floods run to megabytes.
    pub async fn until_output(&mut self, needle: &str) {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(30);
        let mut searched: usize = 0;
        loop {
            // A reset cleared the output: search it from its start again.
            if searched > self.out.len() {
                searched = 0;
            }
            let from = searched.saturating_sub(needle.len());
            if String::from_utf8_lossy(&self.out[from.min(self.out.len())..]).contains(needle) {
                return;
            }
            searched = self.out.len();
            assert!(
                tokio::time::Instant::now() < deadline,
                "no {needle:?} within 30 s"
            );
            assert!(
                self.closed.is_none(),
                "closed while waiting for {needle:?}: {}",
                self.text()
            );
            self.step().await;
        }
    }

    pub async fn until_seen(&mut self, kind: &str) -> Value {
        loop {
            if let Some(text) = self.texts.iter().rev().find(|t| t["t"] == kind) {
                return text.clone();
            }
            assert!(self.closed.is_none(), "closed while waiting for {kind}");
            self.step().await;
        }
    }

    pub async fn until_closed(&mut self) -> u16 {
        while self.closed.is_none() {
            self.step().await;
        }
        self.closed.unwrap()
    }

    pub async fn type_line(&mut self, line: &str) {
        self.ws
            .send(Message::binary(format!("{line}\n").into_bytes()))
            .await
            .unwrap();
    }

    pub async fn resize(&mut self, cols: u16, rows: u16) {
        let text = json!({ "t": "resize", "cols": cols, "rows": rows }).to_string();
        self.ws.send(Message::text(text)).await.unwrap();
    }

    /// The order every attach starts with: size, maybe reset, replayed data, live.
    pub fn starts_in_order(&self) {
        let live = self
            .seen
            .iter()
            .position(|s| s == "live")
            .expect("a live frame");
        assert_eq!(self.seen[0], "size", "{:?}", self.seen);
        assert!(
            self.seen[1..live]
                .iter()
                .all(|s| s == "data" || s == "reset"),
            "only (reset and) replay before live: {:?}",
            self.seen
        );
    }
}

pub async fn open(app: &Application, token: &str, runner_id: &str) -> String {
    let body =
        json!({ "runner_id": runner_id, "folder": { "kind": "home" }, "cols": 80, "rows": 24 });
    let created = app.post("/api/terminals").token(token).json(body).await;
    created.assert_status(201);
    let json = created.json();
    assert_eq!(json["state"], "running");
    assert_eq!(json["title"], "Home");
    json["id"].as_str().unwrap().into()
}

pub async fn terminal(app: &Application, token: &str, id: &str) -> Value {
    app.get(format!("/api/terminals/{id}"))
        .token(token)
        .await
        .json()
}
