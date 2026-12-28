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

/// Prints what ssh was given and where it runs; on a first line it "logs in" (takes the
/// terminal over, as ssh does when its session starts); on a second it exits 7.
const FAKE_SSH: &str = "#!/bin/sh
printf 'args:%s\\n' \"$*\"
[ -n \"$SSH_ASKPASS\" ] && printf 'askpass:[%s]\\n' \"$(\"$SSH_ASKPASS\" \"deploy@web's password: \")\"
printf 'pwd:%s\\n' \"$(pwd)\"
IFS= read -r line
stty raw -echo
printf 'in\\n'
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

/// Connects to `host`, waits for the fake ssh to start, and returns the viewer, the terminal
/// and its private folder under the machine's `dir`.
async fn connect(
    app: &Application,
    core: &str,
    token: &str,
    runner: &str,
    (host, dir): (&str, &Path),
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
    // ssh runs at home, not in its key folder.
    viewer
        .until_output(&format!("pwd:{}", std::env::var("HOME").unwrap()))
        .await;
    (viewer, terminal.clone(), dir.join("term-files").join(id))
}

async fn host(app: &Application, token: &str, id: &str) -> Value {
    app.get(format!("/api/hosts/{id}"))
        .token(token)
        .await
        .json()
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

    let (mut viewer, terminal, folder) =
        connect(&app, &core, &token, &runner, (web_id, &dir.0)).await;
    assert_eq!(terminal["title"], "web");
    assert_eq!(terminal["host_id"], web_id);
    assert_eq!(terminal["folder"], json!({ "kind": "home" }));
    let sessions = format!("/api/hosts/{web_id}/connections");
    let running = app.get(&sessions).token(&token).await.json();
    assert_eq!(running[0]["state"], "running");
    assert_eq!(running[0]["terminal_id"], terminal["id"]);
    assert_eq!(running[0]["runner_id"], runner.as_str());
    let f = folder.display();
    viewer
        .until_output(&format!("args:-p 2222 -l deploy -i {f}/key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -- web.example.com"))
        .await;
    // The key is in the terminal's own folder, by its absolute path, private, while it runs.
    assert_eq!(mode(&folder), 0o700);
    assert_eq!(mode(&folder.join("key")), 0o600);
    assert_eq!(std::fs::read_to_string(folder.join("key")).unwrap(), KEY);
    assert_eq!(
        app.get(format!(
            "/api/terminals/{}",
            terminal["id"].as_str().unwrap()
        ))
        .token(&token)
        .await
        .json()["path"],
        std::env::var("HOME").unwrap(),
        "its path is home"
    );
    // Not connected while ssh prompts; connected once it logs in (takes the terminal over).
    assert!(
        host(&app, &token, web_id)
            .await
            .get("last_connected_at")
            .is_none()
    );
    viewer.type_line("login").await;
    viewer.until_output("in").await;
    until("logging in sets last_connected_at", async || {
        host(&app, &token, web_id).await["last_connected_at"].is_string()
    })
    .await;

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

    // A stored password: answered once by the machine's askpass, from a private file.
    let pw = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "pw", "user": "deploy", "hostname": "web", "auth": { "kind": "password" },
            "password": " s3cret " }))
        .await
        .json();
    let pw_id = pw["id"].as_str().unwrap();
    let (mut viewer, terminal, folder) =
        connect(&app, &core, &token, &runner, (pw_id, &dir.0)).await;
    viewer.until_output("askpass:[ s3cret ]").await;
    assert!(!folder.join("password").exists(), "read once, then gone");
    viewer.type_line("login").await;
    viewer.type_line("bye").await;
    viewer.until_seen("exit").await;
    until("its folder is gone", async || !folder.exists()).await;
    let id = terminal["id"].as_str().unwrap();
    app.delete(format!("/api/terminals/{id}"))
        .token(&token)
        .await
        .assert_no_content();

    // Through a jump host that logs in with the key: a config file names it, with the key.
    let inner = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "inner", "hostname": "10.0.0.5", "jump_host_id": web_id }))
        .await
        .json();
    let inner_id = inner["id"].as_str().unwrap();
    let (mut viewer, _, folder) = connect(&app, &core, &token, &runner, (inner_id, &dir.0)).await;
    let f = folder.display();
    viewer
        .until_output(&format!(
            "args:-p 22 -F {f}/ssh_config -J ainkrad-jump-1 -- 10.0.0.5"
        ))
        .await;
    let config = std::fs::read_to_string(folder.join("ssh_config")).unwrap();
    let expected = format!(
        "Host ainkrad-jump-1\n  HostName web.example.com\n  Port 2222\n  User deploy\n  IdentityFile \"{f}/jump_key_1\"\n"
    );
    assert!(config.starts_with(&expected), "{config}");
    assert_eq!(
        std::fs::read_to_string(folder.join("jump_key_1")).unwrap(),
        KEY
    );
    // Left at the prompt and ended: never connected.
    let id = viewer_terminal(&app, &token, inner_id).await;
    app.delete(format!("/api/terminals/{id}"))
        .token(&token)
        .await
        .assert_ok();
    viewer.until_seen("exit").await;
    assert!(
        host(&app, &token, inner_id)
            .await
            .get("last_connected_at")
            .is_none()
    );
    until("the jump's files are gone", async || !folder.exists()).await;

    // A host deleted while it connects: a 404, and no terminal is made.
    let stale = app::models::Host::find(inner_id).await.unwrap().unwrap();
    app.delete(format!("/api/hosts/{inner_id}"))
        .token(&token)
        .await
        .assert_no_content();
    let count = async || {
        app.get("/api/terminals")
            .token(&token)
            .await
            .json()
            .as_array()
            .unwrap()
            .len()
    };
    let before = count().await;
    let error = app::hosts::connect(&stale, runner.clone(), 80, 24)
        .await
        .unwrap_err();
    assert_eq!(error.status().as_u16(), 404, "{error}");
    assert_eq!(count().await, before);

    // Nothing of the key was said in an event.
    let log = app
        .get("/api/events")
        .token(&token)
        .await
        .json()
        .to_string();
    assert!(!log.contains("PRIVATE KEY"));
}

/// The newest terminal of a host.
async fn viewer_terminal(app: &Application, token: &str, host: &str) -> String {
    let list = app
        .get(format!("/api/hosts/{host}/connections"))
        .token(token)
        .await
        .json();
    list[0]["terminal_id"].as_str().unwrap().to_owned()
}

#[laravel::test]
async fn a_check_asks_a_machine_to_dial_and_keeps_the_answer_a_minute(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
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
    let (other_token, other) = paired(&app, app::models::Kind::Runner).await;
    let other_dir = Dir::new();
    let (_other_terminals, _other_machine) = machine_from(&core, &other, &other_token, |to_core| {
        Terminals::new(&other_dir.0, "/bin/sh".into(), to_core)
    });
    until("both machines are online", async || {
        let runners = app.get("/api/runners").token(&token).await.json();
        runners
            .as_array()
            .unwrap()
            .iter()
            .filter(|r| r["online"] == true)
            .count()
            == 2
    })
    .await;
    let check = async |id: &str, runner: &str| {
        let answer = app
            .post(format!("/api/hosts/{id}/check"))
            .token(&token)
            .json(json!({ "runner_id": runner }))
            .await;
        answer.assert_ok();
        answer.json()
    };
    let first = check(up, &runner).await;
    assert_eq!(first["status"], "reachable");
    drop(listener);
    // Within a minute the answer is the kept one: no second dial from that machine…
    let again = check(up, &runner).await;
    assert_eq!(
        (&again["status"], &again["checked_at"]),
        (&first["status"], &first["checked_at"])
    );
    // …but another machine dials for itself, and its answer is the newest.
    assert_eq!(check(up, &other).await["status"], "offline");
    assert_eq!(host(&app, &token, up).await["status"], "offline");

    let down = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "down", "hostname": "127.0.0.1", "port": port }))
        .await
        .json();
    assert_eq!(
        check(down["id"].as_str().unwrap(), &runner).await["status"],
        "offline"
    );

    // A host behind a jump host can't be dialled: its jump host is, and it reads behind_jump.
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let jump = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "jump", "hostname": "127.0.0.1", "port": port }))
        .await
        .json();
    let behind = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "behind", "hostname": "10.255.255.1", "jump_host_id": jump["id"] }))
        .await
        .json();
    assert_eq!(
        check(behind["id"].as_str().unwrap(), &runner).await["status"],
        "behind_jump"
    );
}

#[laravel::test]
async fn a_host_that_shows_no_keys_says_so(app: Application) {
    let (token, _) = paired(&app, app::models::Kind::App).await;
    let (runner_token, runner) = paired(&app, app::models::Kind::Runner).await;
    let core = serve(&app).await;
    // Bound, never listening: nothing answers the scan.
    let held = tokio::net::TcpSocket::new_v4().unwrap();
    held.bind("127.0.0.1:0".parse().unwrap()).unwrap();
    let port = held.local_addr().unwrap().port();
    let host = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "quiet", "hostname": "127.0.0.1", "port": port }))
        .await
        .json();
    let host = host["id"].as_str().unwrap();
    let dir = Dir::new();
    let (_terminals, _machine) = machine_from(&core, &runner, &runner_token, |to_core| {
        Terminals::new(&dir.0, "/bin/sh".into(), to_core)
    });
    until("the machine is online", async || {
        app.get("/api/runners").token(&token).await.json()[0]["online"] == true
    })
    .await;
    let answer = app
        .post(format!("/api/hosts/{host}/keys"))
        .token(&token)
        .json(json!({}))
        .await;
    answer.assert_status(422);
    assert!(
        answer
            .json()
            .to_string()
            .contains("didn't show its SSH keys")
    );
}
