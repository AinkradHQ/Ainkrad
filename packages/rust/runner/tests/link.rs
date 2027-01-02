//! The link against a fake Core: a WebSocket server on a random local port.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::time::Duration;

use ainkrad_protocol::ids::DeviceId;
use ainkrad_protocol::link::{Down, Up};
use ainkrad_runner::link::{Backoff, Stopped, run};
use ainkrad_runner::state::Credentials;
use futures_util::{SinkExt, StreamExt};
use tokio::net::TcpListener;
use tokio::sync::mpsc;
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::handshake::server::{ErrorResponse, Request, Response};
use tokio_tungstenite::tungstenite::http::StatusCode;

type Core = tokio_tungstenite::WebSocketStream<tokio::net::TcpStream>;

const FAST: Backoff = Backoff {
    min: Duration::from_millis(10),
    max: Duration::from_millis(50),
};

async fn listener() -> (TcpListener, Credentials) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let credentials = Credentials {
        core_url: format!("http://{}", listener.local_addr().unwrap()),
        device_id: DeviceId::generate(),
        token: "ak_run_secret".into(),
        fingerprint: None,
    };
    (listener, credentials)
}

/// Accepts one machine, checking it sent its token on the link path.
async fn accept(listener: &TcpListener) -> Core {
    let (stream, _) = listener.accept().await.unwrap();
    tokio_tungstenite::accept_hdr_async(stream, |request: &Request, response: Response| {
        assert_eq!(request.uri().path(), "/api/runner/link");
        assert_eq!(request.headers()["authorization"], "Bearer ak_run_secret");
        Ok(response)
    })
    .await
    .unwrap()
}

async fn receive(core: &mut Core) -> Up {
    loop {
        let frame = timeout(Duration::from_secs(5), core.next())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        if let Message::Text(text) = frame {
            return serde_json::from_str(&text).unwrap();
        }
    }
}

async fn send(core: &mut Core, frame: &str) {
    core.send(Message::text(frame)).await.unwrap();
}

fn hello() -> Up {
    Up::Hello {
        version: "0.0.0".into(),
        platform: "linux-x64".into(),
        agents: vec![],
        sessions: vec![],
        slots: Some(4),
        memory_mb: None,
        tools: None,
        renews_github: None,
        terminals: vec![],
        api: None,
        update: None,
    }
}

#[tokio::test]
async fn hello_comes_first_then_frames_flow_both_ways() {
    let (listener, credentials) = listener().await;
    let (down, mut from_core) = mpsc::channel(8);
    let (to_core, up) = mpsc::channel(8);
    let machine = tokio::spawn(async move { run(&credentials, hello, down, up, FAST).await });

    let mut core = accept(&listener).await;
    assert_eq!(receive(&mut core).await, hello());

    let id = DeviceId::generate();
    send(&mut core, r#"{"t":"something.new","x":1}"#).await;
    send(
        &mut core,
        &format!(r#"{{"t":"welcome","runner_id":"{id}","ack":[]}}"#),
    )
    .await;
    send(&mut core, r#"{"t":"ping"}"#).await;

    // Unknown frames are skipped, pings answered by the link itself, the rest passed on.
    assert_eq!(
        from_core.recv().await.unwrap(),
        Down::Welcome {
            runner_id: id,
            ack: vec![]
        }
    );
    // Each pong says how much memory the machine has left.
    assert!(matches!(
        receive(&mut core).await,
        Up::Pong {
            free_memory_mb: Some(_),
            low_memory: Some(_)
        }
    ));

    let bare = Up::Pong {
        free_memory_mb: None,
        low_memory: None,
    };
    to_core.send(bare.clone()).await.unwrap();
    assert_eq!(receive(&mut core).await, bare);

    // The sessions closing their side stops the link.
    drop(to_core);
    let stopped = timeout(Duration::from_secs(5), machine)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert_eq!(stopped, Stopped::Shutdown);
}

#[tokio::test]
async fn it_reconnects_and_says_hello_again_after_core_drops_it() {
    let (listener, credentials) = listener().await;
    let (down, _from_core) = mpsc::channel(8);
    let (_to_core, up) = mpsc::channel(8);
    tokio::spawn(async move { run(&credentials, hello, down, up, FAST).await });

    let mut core = accept(&listener).await;
    assert_eq!(receive(&mut core).await, hello());
    core.close(None).await.unwrap();
    drop(core);

    let mut again = timeout(Duration::from_secs(5), accept(&listener))
        .await
        .unwrap();
    assert_eq!(receive(&mut again).await, hello());
}

#[tokio::test]
async fn it_stops_when_core_no_longer_knows_its_token() {
    let (listener, credentials) = listener().await;
    let (down, _from_core) = mpsc::channel(8);
    let (_to_core, up) = mpsc::channel(8);
    let machine = tokio::spawn(async move { run(&credentials, hello, down, up, FAST).await });

    let (stream, _) = listener.accept().await.unwrap();
    let refused = tokio_tungstenite::accept_hdr_async(stream, |_: &Request, _: Response| {
        let mut response = ErrorResponse::new(None);
        *response.status_mut() = StatusCode::UNAUTHORIZED;
        Err(response)
    })
    .await;
    assert!(refused.is_err());

    let stopped = timeout(Duration::from_secs(5), machine)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert_eq!(stopped, Stopped::Revoked);
}

#[tokio::test]
async fn a_core_that_drops_every_link_at_once_is_redialled_ever_slower() {
    let (listener, credentials) = listener().await;
    let (down, _from_core) = mpsc::channel(8);
    let (_to_core, up) = mpsc::channel(8);
    let backoff = Backoff {
        min: Duration::from_millis(10),
        max: Duration::from_secs(2),
    };
    tokio::spawn(async move { run(&credentials, hello, down, up, backoff).await });

    let mut accepted = Vec::new();
    for _ in 0..6 {
        let mut core = timeout(Duration::from_secs(5), accept(&listener))
            .await
            .unwrap();
        accepted.push(tokio::time::Instant::now());
        assert_eq!(receive(&mut core).await, hello());
        core.close(None).await.unwrap();
    }
    // The sixth wait is at least half of 10 ms × 2⁴; without growth it would stay under 10 ms.
    let last_gap = accepted[5] - accepted[4];
    assert!(last_gap >= Duration::from_millis(70), "{last_gap:?}");
}
