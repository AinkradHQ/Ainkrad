//! `host.check`: whether this machine reaches a host's port, for its reachable dot.

use std::time::Duration;

use ainkrad_protocol::link::Up;
use serde_json::json;
use tokio::net::TcpStream;
use tokio::time::timeout;

/// A host whose port doesn't answer within this is offline (DNS included).
const WITHIN: Duration = Duration::from_secs(3);

/// Tries a TCP connection to `host:port`; the reply says `{reachable}`.
pub async fn check(req: u64, host: &str, port: u16) -> Up {
    let reachable = matches!(
        timeout(WITHIN, TcpStream::connect((host, port))).await,
        Ok(Ok(_))
    );
    Up::Reply {
        req,
        ok: true,
        data: Some(json!({ "reachable": reachable })),
        error: None,
        code: None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn an_open_port_is_reachable_and_a_closed_one_isnt() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let open = listener.local_addr().unwrap().port();
        let reachable = |up: Up| match up {
            Up::Reply { data: Some(d), .. } => d["reachable"].as_bool().unwrap(),
            other => panic!("{other:?}"),
        };
        assert!(reachable(check(1, "127.0.0.1", open).await));
        // Bound but not listening: refused, and held, so a parallel test can't take the port in between.
        let held = tokio::net::TcpSocket::new_v4().unwrap();
        held.bind("127.0.0.1:0".parse().unwrap()).unwrap();
        let closed = held.local_addr().unwrap().port();
        assert!(!reachable(check(2, "127.0.0.1", closed).await));
        drop(listener);
        assert!(!reachable(check(3, "no-such-host.invalid", 22).await));
    }
}
