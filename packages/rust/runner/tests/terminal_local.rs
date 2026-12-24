//! A viewer on this computer (`terminal::local`): it reads a terminal's output from an offset and
//! types into it without Core; a wrong token or an unknown terminal is refused.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::time::Duration;

use ainkrad_protocol::api::read_output_frame;
use ainkrad_protocol::link::term::Folder;
use ainkrad_runner::state::State;
use ainkrad_runner::terminal::local;
use futures_util::{SinkExt, StreamExt};
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;

#[path = "support/machine.rs"]
mod machine;
use machine::Machine;

#[tokio::test]
async fn a_viewer_here_reads_and_types_without_core() {
    let mut machine = Machine::new();
    let term = machine.open(Folder::Home);
    machine.until_output(&term, "$ ").await;
    let state = State::at(machine.dir());
    tokio::spawn(local::serve(
        machine.terminals.clone(),
        state,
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
    let port = found["port"].as_u64().unwrap();
    let token = found["token"].as_str().unwrap();
    let connect = |path: String, token: &str| {
        let mut request = format!("ws://127.0.0.1:{port}{path}")
            .into_client_request()
            .unwrap();
        let bearer = format!("Bearer {token}").parse().unwrap();
        request.headers_mut().insert("authorization", bearer);
        tokio_tungstenite::connect_async(request)
    };

    assert!(
        connect(format!("/terminals/{term}?after=0"), "wrong")
            .await
            .is_err()
    );
    assert!(
        connect("/terminals/nope?after=0".into(), token)
            .await
            .is_err()
    );

    let (mut socket, _) = connect(format!("/terminals/{term}?after=0"), token)
        .await
        .unwrap();
    socket
        .send(Message::Binary(b"say local\n".to_vec().into()))
        .await
        .unwrap();
    let mut drawn = Vec::new();
    tokio::time::timeout(Duration::from_secs(10), async {
        while !String::from_utf8_lossy(&drawn).contains("said:local") {
            let Some(Ok(Message::Binary(frame))) = socket.next().await else {
                panic!("the socket closed");
            };
            let (offset, data) = read_output_frame(&frame).unwrap();
            // From the start, with no gap: the replay, then each chunk as it was written.
            assert_eq!(offset, drawn.len() as u64);
            drawn.extend_from_slice(data);
        }
    })
    .await
    .expect("the typed line's answer");
    assert!(String::from_utf8_lossy(&drawn).starts_with("$ "));
}
