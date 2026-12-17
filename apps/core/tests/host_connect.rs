//! Connecting to a host end to end inside one process: Core on a real port, the machine's own
//! link and terminals, a fake `ssh` (a script that prints its arguments and folder) and a viewer.
//! Also the reachability check, answered by the machine's real TCP dial.
#![allow(clippy::unwrap_used)]

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use ainkrad_runner::terminal::Terminals;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/terminals.rs"]
mod support;
use support::*;

/// Prints what ssh was given and where it runs, then waits for a line and exits 7.
const FAKE_SSH: &str = "#!/bin/sh
printf 'args:%s\\n' \"$*\"
printf 'pwd:%s\\n' \"$(pwd)\"
IFS= read -r line
exit 7
";

const KEY: &str = "-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACC8Ip1IMqz4q8x7q8IDAlHRMBWJsyEAo5oYgkV/Mkf5fwAAAJCNW4VKjVuF
SgAAAAtzc2gtZWQyNTUxOQAAACC8Ip1IMqz4q8x7q8IDAlHRMBWJsyEAo5oYgkV/Mkf5fw
AAAEALXrtI/2EWAn4M9P/dizrt122/fN3sxETw2X2Xg4UolLwinUgyrPirzHurwgMCUdEw
FYmzIQCjmhiCRX8yR/l/AAAAB2ZpeHR1cmUBAgMEBQY=
-----END OPENSSH PRIVATE KEY-----
";

/// The machine's own state folder, removed when dropped (parallel tests share the temp folder,
/// and a machine sweeps its terminals' files when it starts).
struct Dir(PathBuf);

impl Dir {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!(
            "ainkrad-hosts-{}",
            ainkrad_protocol::ids::HostId::generate()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let ssh = dir.join("ssh");
        std::fs::write(&ssh, FAKE_SSH).unwrap();
        std::fs::set_permissions(&ssh, std::fs::Permissions::from_mode(0o755)).unwrap();
        Self(dir)
    }
}

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn mode(path: &Path) -> u32 {
    std::fs::metadata(path).unwrap().permissions().mode() & 0o777
}

/// Connects to `host`, waits for the fake ssh's output, and returns the viewer, the terminal
/// and its private folder.
async fn connect(
    app: &Application,
    core: &str,
    token: &str,
    runner: &str,
    host: &str,
) -> (Viewer, Value, PathBuf) {
    let opened = app
        .post(format!("/api/hosts/{host}/connect"))
        .token(token)
        .json(json!({ "runner_id": runner, "cols": 80, "rows": 24 }))
        .await;
    opened.assert_created();
    let terminal = opened.json();
    let id = terminal["id"].as_str().unwrap();
    let mut viewer = Viewer::attach(core, token, id, None).await;
    viewer.until_output("pwd:/").await;
    viewer.until_output("\r\n").await;
    let text = viewer.text();
    let pwd = text
        .split("pwd:")
        .nth(1)
        .unwrap()
        .lines()
        .next()
        .unwrap()
        .trim();
    (viewer, terminal, PathBuf::from(pwd))
}

#[laravel::test]
async fn a_host_connects_through_ssh_with_its_key_which_is_gone_after(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let dir = Dir::new();
    let (_terminals, _machine) = machine_from(&core, &runner, &runner_token, |to_core| {
        Terminals::new(&dir.0, "/bin/sh".into(), to_core).ssh_at(dir.0.join("ssh"))
    });
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let key = app
        .post("/api/ssh-keys")
        .token(&token)
        .json(json!({ "name": "fixture", "private_key": KEY }))
        .await
        .json()["id"]
        .clone();
    let web = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "web", "user": "deploy", "hostname": "web.example.com", "port": 2222,
            "auth": { "kind": "key", "key_id": key }, "options": { "StrictHostKeyChecking": "accept-new" } }))
        .await
        .json();
    let web_id = web["id"].as_str().unwrap();

    let (mut viewer, terminal, folder) = connect(&app, &core, &token, &runner, web_id).await;
    assert_eq!(terminal["title"], "web");
    assert_eq!(terminal["host_id"], web_id);
    assert_eq!(terminal["folder"], json!({ "kind": "home" }));
    let sessions = format!("/api/hosts/{web_id}/connections");
    let running = app.get(&sessions).token(&token).await.json();
    assert_eq!(running[0]["state"], "running");
    assert_eq!(running[0]["terminal_id"], terminal["id"]);
    assert_eq!(running[0]["runner_id"], runner.as_str());
    viewer
        .until_output("args:-p 2222 -l deploy -i key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -- web.example.com")
        .await;
    // The key is in the terminal's own folder, private, only while it runs.
    assert!(
        folder.starts_with(dir.0.canonicalize().unwrap()) || folder.starts_with(&dir.0),
        "{folder:?}"
    );
    assert_eq!(mode(&folder), 0o700);
    assert_eq!(mode(&folder.join("key")), 0o600);
    assert_eq!(std::fs::read_to_string(folder.join("key")).unwrap(), KEY);
    let host = app
        .get(format!("/api/hosts/{web_id}"))
        .token(&token)
        .await
        .json();
    assert!(host["last_connected_at"].is_string());

    viewer.type_line("bye").await;
    let exit = viewer.until_seen("exit").await;
    assert_eq!(exit["code"], 7);
    until("its files are gone", async || !folder.exists()).await;
    // Its recent session says how it ended, and outlives the terminal.
    let ended = app.get(&sessions).token(&token).await.json();
    assert_eq!(ended.as_array().unwrap().len(), 1);
    assert_eq!(
        (
            &ended[0]["state"],
            &ended[0]["reason"],
            &ended[0]["exit_code"]
        ),
        (&json!("ended"), &json!("exited"), &json!(7))
    );
    assert!(ended[0]["ended_at"].is_string());
    let id = terminal["id"].as_str().unwrap();
    app.delete(format!("/api/terminals/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    assert_eq!(app.get(&sessions).token(&token).await.json(), ended);

    // Through a jump host that logs in with the key: a config file names it, with the key.
    let inner = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "inner", "hostname": "10.0.0.5", "jump_host_id": web_id }))
        .await
        .json();
    let (mut viewer, _, folder) =
        connect(&app, &core, &token, &runner, inner["id"].as_str().unwrap()).await;
    viewer
        .until_output("args:-p 22 -F ssh_config -J ainkrad-jump -- 10.0.0.5")
        .await;
    let config = std::fs::read_to_string(folder.join("ssh_config")).unwrap();
    assert!(config.starts_with("Host ainkrad-jump\n  HostName web.example.com\n  Port 2222\n  User deploy\n  IdentityFile jump_key\n"), "{config}");
    assert_eq!(
        std::fs::read_to_string(folder.join("jump_key")).unwrap(),
        KEY
    );
    viewer.type_line("bye").await;
    viewer.until_seen("exit").await;
    until("the jump's files are gone", async || !folder.exists()).await;

    // Nothing of the key was said in an event.
    let log = app
        .get("/api/events")
        .token(&token)
        .await
        .json()
        .to_string();
    assert!(!log.contains("PRIVATE KEY"));
}

#[laravel::test]
async fn a_check_asks_a_machine_to_dial_and_keeps_the_answer_a_minute(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    let check = async |id: &str| {
        let answer = app
            .post(format!("/api/hosts/{id}/check"))
            .token(&token)
            .json(json!({}))
            .await;
        answer.assert_ok();
        answer.json()
    };
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let up = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "up", "hostname": "127.0.0.1", "port": port }))
        .await
        .json();
    let up = up["id"].as_str().unwrap();
    app.post(format!("/api/hosts/{up}/check"))
        .token(&token)
        .json(json!({}))
        .await
        .assert_status(503);

    let dir = Dir::new();
    let (_terminals, _machine) = machine_from(&core, &runner, &runner_token, |to_core| {
        Terminals::new(&dir.0, "/bin/sh".into(), to_core)
    });
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let first = check(up).await;
    assert_eq!(first["status"], "reachable");
    drop(listener);
    // Within a minute the answer is the kept one: no second dial.
    let again = check(up).await;
    assert_eq!(
        (&again["status"], &again["checked_at"]),
        (&first["status"], &first["checked_at"])
    );
    assert_eq!(
        app.get("/api/hosts").token(&token).await.json()[0]["status"],
        "reachable"
    );

    let down = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "down", "hostname": "127.0.0.1", "port": port }))
        .await
        .json();
    assert_eq!(
        check(down["id"].as_str().unwrap()).await["status"],
        "offline"
    );
}
