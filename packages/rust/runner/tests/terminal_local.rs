//! A viewer on this computer (`terminal::local`): it reads a terminal's output from an offset and
//! types into it without Core; a wrong token or an unknown terminal is refused, an `after` the
//! ring no longer holds starts at its oldest byte, and the socket closes when the terminal ends.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::time::Duration;

use ainkrad_protocol::api::read_output_frame;
use ainkrad_protocol::link::term::Folder;
use ainkrad_runner::state::State;
use ainkrad_runner::terminal::local;
use futures_util::{SinkExt, StreamExt};
use tokio::net::TcpStream;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};

#[path = "support/machine.rs"]
mod machine;
use machine::Machine;

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

/// Serves `machine`'s terminals here, and returns the port and token from [`local::FILE`].
async fn serve(machine: &Machine) -> (u64, String) {
    tokio::spawn(local::serve(
        machine.terminals.clone(),
        State::at(machine.dir()),
        "machine-1".into(),
    ));
    let file = machine.dir().join(local::FILE);
    let found: serde_json::Value = tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            if let Ok(text) = std::fs::read_to_string(&file) {
                break serde_json::from_str(&text).unwrap();
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap();
    assert_eq!(found["device_id"], "machine-1");
    let token = found["token"].as_str().unwrap().to_owned();
    (found["port"].as_u64().unwrap(), token)
}

async fn connect(
    port: u64,
    path: &str,
    token: &str,
) -> tokio_tungstenite::tungstenite::Result<Socket> {
    let mut request = format!("ws://127.0.0.1:{port}{path}")
        .into_client_request()
        .unwrap();
    let bearer = format!("Bearer {token}").parse().unwrap();
    request.headers_mut().insert("authorization", bearer);
    Ok(tokio_tungstenite::connect_async(request).await?.0)
}

/// The next output frame's offset and bytes; None once the socket closes.
async fn frame(socket: &mut Socket) -> Option<(u64, Vec<u8>)> {
    match tokio::time::timeout(Duration::from_secs(10), socket.next())
        .await
        .unwrap()
    {
        Some(Ok(Message::Binary(frame))) => {
            let (offset, data) = read_output_frame(&frame).unwrap();
            Some((offset, data.to_vec()))
        }
        _ => None,
    }
}

#[tokio::test]
async fn a_viewer_here_reads_and_types_without_core() {
    let mut machine = Machine::new();
    let term = machine.open(Folder::Home);
    machine.until_output(&term, "$ ").await;
    let (port, token) = serve(&machine).await;

    assert!(
        connect(port, &format!("/terminals/{term}?after=0"), "wrong")
            .await
            .is_err()
    );
    assert!(
        connect(port, "/terminals/nope?after=0", &token)
            .await
            .is_err()
    );

    let mut socket = connect(port, &format!("/terminals/{term}?after=0"), &token)
        .await
        .unwrap();
    socket
        .send(Message::Binary(b"say local\n".to_vec().into()))
        .await
        .unwrap();
    let mut drawn = Vec::new();
    tokio::time::timeout(Duration::from_secs(10), async {
        while !String::from_utf8_lossy(&drawn).contains("said:local") {
            let (offset, data) = frame(&mut socket).await.expect("the socket stays open");
            // From the start, with no gap: the replay, then each chunk as it was written.
            assert_eq!(offset, drawn.len() as u64);
            drawn.extend_from_slice(&data);
        }
    })
    .await
    .expect("the typed line's answer");
    assert!(String::from_utf8_lossy(&drawn).starts_with("$ "));
}

#[tokio::test]
async fn an_after_the_ring_dropped_starts_at_its_oldest_byte() {
    let mut machine = Machine::new();
    let term = machine.open(Folder::Home);
    machine.type_line(&term, "flood 1200000");
    machine.until_output(&term, "flooded").await;
    let (port, token) = serve(&machine).await;
    let mut socket = connect(port, &format!("/terminals/{term}?after=0"), &token)
        .await
        .unwrap();
    let (offset, data) = frame(&mut socket).await.unwrap();
    // Past the viewer's cursor: the app leaves that gap to Core.
    assert!(offset > 0);
    assert!(String::from_utf8_lossy(&data).contains("flooded"));
}

#[tokio::test]
async fn the_socket_closes_when_the_terminal_ends() {
    let mut machine = Machine::new();
    let term = machine.open(Folder::Home);
    machine.until_output(&term, "$ ").await;
    let (port, token) = serve(&machine).await;
    let mut socket = connect(port, &format!("/terminals/{term}?after=0"), &token)
        .await
        .unwrap();
    assert!(frame(&mut socket).await.is_some());
    machine.type_line(&term, "exit 0");
    machine.until_exit(&term).await;
    while frame(&mut socket).await.is_some() {}
}
