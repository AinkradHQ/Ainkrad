//! Hosts (M3): CRUD per the contract, each write an event in its transaction; the boundary
//! refuses anything that could reach ssh as an option; jump chains stay short and loop-free.
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/terminals.rs"]
mod support;
use support::paired;

async fn token(app: &Application) -> String {
    paired(app, app::models::Kind::App).await.0
}

async fn events(app: &Application, token: &str) -> Vec<Value> {
    let events = app.get("/api/events").token(token).await.json();
    events.as_array().unwrap().clone()
}

#[laravel::test]
async fn a_host_is_added_changed_cleared_and_deleted_with_events(app: Application) {
    let token = token(&app).await;
    let project = app
        .post("/api/projects")
        .token(&token)
        .json(json!({ "name": "demo" }))
        .await
        .json()["id"]
        .clone();
    let created = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({
            "user": "deploy", "hostname": "web.example.com", "group": "Production",
            "forwards": [{ "local_port": 5432, "remote_host": "localhost", "remote_port": 5432 }],
            "options": { "ServerAliveInterval": "30" }, "projects": [project], "notes": "the web box"
        }))
        .await;
    created.assert_created().assert_json(json!({
        "name": "web.example.com", "user": "deploy", "port": 22, "auth": { "kind": "agent" },
        "group": "Production", "projects": [project], "status": "unknown",
        "options": { "ServerAliveInterval": "30" },
    }));
    let id = created.json()["id"].as_str().unwrap().to_owned();
    assert!(id.starts_with("hst_"));

    let edited = app
        .patch(format!("/api/hosts/{id}"))
        .token(&token)
        .json(json!({ "name": "web", "port": 2222 }))
        .await;
    edited.assert_ok().assert_json(
        json!({ "name": "web", "port": 2222, "user": "deploy", "group": "Production" }),
    );
    // The Mac's kit never sends null: "" clears an optional field, and so does null.
    let cleared = app
        .patch(format!("/api/hosts/{id}"))
        .token(&token)
        .json(json!({ "group": "", "user": "", "notes": null, "os": "" }))
        .await
        .assert_ok()
        .json();
    for field in ["group", "user", "notes", "os"] {
        assert!(cleared.get(field).is_none(), "{field} cleared: {cleared}");
    }
    assert_eq!(
        app.get("/api/hosts").token(&token).await.json()[0]["name"],
        "web"
    );

    app.delete(format!("/api/hosts/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    app.get(format!("/api/hosts/{id}"))
        .token(&token)
        .await
        .assert_not_found();
    let kinds: Vec<Value> = events(&app, &token)
        .await
        .into_iter()
        .filter(|e| e["kind"].as_str().unwrap().starts_with("host."))
        .map(|e| e["kind"].clone())
        .collect();
    assert_eq!(
        kinds,
        [
            "host.created",
            "host.updated",
            "host.updated",
            "host.deleted"
        ]
    );
}

#[laravel::test]
async fn anything_that_could_reach_ssh_as_an_option_is_refused(app: Application) {
    let token = token(&app).await;
    let refused = async |body: Value, field: &str| {
        let answer = app
            .post("/api/hosts")
            .token(&token)
            .json(body.clone())
            .await;
        answer.assert_unprocessable();
        assert!(
            answer.json()["error"]["fields"].get(field).is_some(),
            "{field} for {body}: {}",
            answer.json()
        );
    };
    refused(json!({ "hostname": "-oProxyCommand=id" }), "hostname").await;
    refused(json!({ "hostname": "web\nProxyCommand id" }), "hostname").await;
    refused(
        json!({ "hostname": "web", "user": "-oProxyCommand=id" }),
        "user",
    )
    .await;
    refused(json!({ "hostname": "web", "user": "root id" }), "user").await;
    refused(json!({ "hostname": "web", "port": 0 }), "port").await;
    refused(json!({ "hostname": "web", "port": 70000 }), "port").await;
    refused(
        json!({ "hostname": "web", "options": { "ProxyCommand": "id" } }),
        "options.ProxyCommand",
    )
    .await;
    refused(
        json!({ "hostname": "web", "options": { "StrictHostKeyChecking": "no" } }),
        "options.StrictHostKeyChecking",
    )
    .await;
    refused(
        json!({ "hostname": "web", "forwards": [{ "local_port": 1, "remote_host": "-R1:x:1", "remote_port": 1 }] }),
        "forwards.0.remote_host",
    )
    .await;
    refused(
        json!({ "hostname": "web", "auth": { "kind": "key" } }),
        "auth.key_id",
    )
    .await;
    refused(
        json!({ "hostname": "web", "auth": { "kind": "key", "key_id": "key_nope" } }),
        "auth.key_id",
    )
    .await;
    refused(
        json!({ "hostname": "web", "jump_host_id": "hst_nope" }),
        "jump_host_id",
    )
    .await;
    refused(
        json!({ "hostname": "web", "projects": ["prj_nope"] }),
        "projects",
    )
    .await;

    app.post("/api/hosts")
        .token(&token)
        .json(json!({ "hostname": "web" }))
        .await
        .assert_created();
    refused(json!({ "hostname": "web" }), "name").await;
    assert!(
        !events(&app, &token)
            .await
            .iter()
            .any(|e| e.to_string().contains("ProxyCommand")),
        "nothing refused was stored"
    );
}

#[laravel::test]
async fn an_import_adds_all_or_none_and_resolves_jump_hosts_by_name(app: Application) {
    let token = token(&app).await;
    let bad = app
        .post("/api/hosts/import")
        .token(&token)
        .json(json!({ "hosts": [{ "hostname": "a.example.com" }, { "hostname": "-x" }] }))
        .await;
    bad.assert_unprocessable();
    assert!(
        bad.json()["error"]["fields"]
            .get("hosts.1.hostname")
            .is_some()
    );
    assert_eq!(app.get("/api/hosts").token(&token).await.json(), json!([]));

    let imported = app
        .post("/api/hosts/import")
        .token(&token)
        .json(json!({ "hosts": [
            { "name": "inner", "hostname": "10.0.0.5", "jump_host": "bastion" },
            { "name": "bastion", "user": "ops", "hostname": "bastion.example.com", "port": 2200 },
        ] }))
        .await;
    imported.assert_created();
    let hosts = imported.json();
    assert_eq!(hosts[0]["jump_host_id"], hosts[1]["id"]);
    // The jump host can't go while a host jumps through it.
    let bastion = hosts[1]["id"].as_str().unwrap();
    let refused = app
        .delete(format!("/api/hosts/{bastion}"))
        .token(&token)
        .await;
    refused.assert_status(409);
    assert!(
        refused.json()["error"]["message"]
            .as_str()
            .unwrap()
            .contains("inner")
    );
    // "" clears the jump host (the Mac's kit never sends null); then it can go.
    let inner = hosts[0]["id"].as_str().unwrap();
    let cleared = app
        .patch(format!("/api/hosts/{inner}"))
        .token(&token)
        .json(json!({ "jump_host_id": "" }))
        .await
        .assert_ok()
        .json();
    assert!(cleared.get("jump_host_id").is_none(), "{cleared}");
    app.delete(format!("/api/hosts/{bastion}"))
        .token(&token)
        .await
        .assert_no_content();
    let created = events(&app, &token)
        .await
        .into_iter()
        .filter(|e| e["kind"] == "host.created")
        .count();
    assert_eq!(created, 2);
}

#[laravel::test]
async fn a_host_keeps_its_last_50_sessions_and_they_go_with_it(app: Application) {
    use app::models::{HostConnection, TermState, Terminal};
    use laravel::model::create;

    let token = token(&app).await;
    let host = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "hostname": "web" }))
        .await
        .json();
    let host_id = host["id"].as_str().unwrap().to_owned();
    let now = laravel::now().timestamp();
    for minutes in 1..=50 {
        create!(HostConnection {
            id: String::from(ainkrad_protocol::ids::HostConnectionId::generate()),
            host_id: host_id.clone(),
            runner_id: "dev_1".to_owned(),
            terminal_id: format!("trm_old{minutes}"),
            ended_at: Some(now),
            created_at: now - laravel::time::SignedDuration::from_mins(minutes),
        })
        .await
        .unwrap();
    }
    let terminal = create!(Terminal {
        id: "trm_new".to_owned(),
        runner_id: "dev_1".to_owned(),
        folder: laravel::db::Json(ainkrad_protocol::api::TerminalFolder::Home),
        title: "web".to_owned(),
        renamed: false,
        state: TermState::Running,
        host_id: Some(host_id.clone()),
    })
    .await
    .unwrap();
    app::hosts::connections::opened(&host_id, &terminal)
        .await
        .unwrap();

    let all = app
        .get(format!("/api/hosts/{host_id}/connections?limit=50"))
        .token(&token)
        .await
        .json();
    let ids: Vec<&str> = (all.as_array().unwrap().iter())
        .map(|c| c["terminal_id"].as_str().unwrap())
        .collect();
    assert_eq!(ids.len(), 50);
    assert_eq!(
        (ids[0], ids[49]),
        ("trm_new", "trm_old49"),
        "the oldest went"
    );
    assert_eq!(all[0]["state"], "running");
    let page = app
        .get(format!("/api/hosts/{host_id}/connections"))
        .token(&token)
        .await
        .json();
    assert_eq!(page.as_array().unwrap().len(), 20, "20 unless asked");

    app.delete(format!("/api/hosts/{host_id}"))
        .token(&token)
        .await
        .assert_no_content();
    assert_eq!(HostConnection::query().count().await.unwrap(), 0);
}

#[laravel::test]
async fn jump_chains_stop_at_three_hops_and_never_loop(app: Application) {
    let token = token(&app).await;
    let add = async |body: Value| app.post("/api/hosts").token(&token).json(body).await;
    let id = |v: Value| v["id"].as_str().unwrap().to_owned();
    let a = id(add(json!({ "name": "a", "hostname": "a" })).await.json());
    let b = id(
        add(json!({ "name": "b", "hostname": "b", "jump_host_id": a }))
            .await
            .json(),
    );
    let c = id(
        add(json!({ "name": "c", "hostname": "c", "jump_host_id": b }))
            .await
            .json(),
    );
    let d = id(
        add(json!({ "name": "d", "hostname": "d", "jump_host_id": c }))
            .await
            .json(),
    );
    // d → c → b → a is three jumps; a fourth is refused.
    let deep = add(json!({ "name": "e", "hostname": "e", "jump_host_id": d })).await;
    deep.assert_unprocessable();
    assert!(deep.json().to_string().contains("at most 3 jumps"));
    // Pointing a at d would close a loop.
    let looped = app
        .patch(format!("/api/hosts/{a}"))
        .token(&token)
        .json(json!({ "jump_host_id": d }))
        .await;
    looped.assert_unprocessable();
    assert!(
        looped.json().to_string().contains("loop"),
        "{}",
        looped.json()
    );
    // An edit that lengthens the chains of the hosts behind it is refused too.
    let z = id(add(json!({ "name": "z", "hostname": "z" })).await.json());
    app.patch(format!("/api/hosts/{a}"))
        .token(&token)
        .json(json!({ "jump_host_id": z }))
        .await
        .assert_unprocessable();
    // An import can't loop either, and its names match in any case.
    let import = app
        .post("/api/hosts/import")
        .token(&token)
        .json(json!({ "hosts": [
            { "name": "x", "hostname": "x", "jump_host": "Y" },
            { "name": "y", "hostname": "y", "jump_host": "X" },
        ] }))
        .await;
    import.assert_unprocessable();
    assert!(
        import.json()["error"]["fields"]
            .get("hosts.0.jump_host")
            .is_some()
    );
    app.post("/api/hosts/import")
        .token(&token)
        .json(json!({ "hosts": [{ "name": "under-z", "hostname": "u", "jump_host": "Z" }] }))
        .await
        .assert_created()
        .assert_json(json!([{ "jump_host_id": z }]));
    // Two hosts jumping through one: worded for both.
    let refused = app.delete(format!("/api/hosts/{z}")).token(&token).await;
    refused.assert_status(409);
    app.patch(format!("/api/hosts/{c}"))
        .token(&token)
        .json(json!({ "jump_host_id": b }))
        .await
        .assert_ok();
    let e = id(
        add(json!({ "name": "e", "hostname": "e", "jump_host_id": b }))
            .await
            .json(),
    );
    let both = app.delete(format!("/api/hosts/{b}")).token(&token).await;
    both.assert_status(409);
    assert_eq!(
        both.json()["error"]["message"],
        "c, e jump through this host: change that first."
    );
    assert!(!e.is_empty());
}

#[laravel::test]
async fn hosts_speak_plainly_and_tidy_what_they_are_given(app: Application) {
    let token = token(&app).await;
    let refused = async |body: Value| {
        let answer = app.post("/api/hosts").token(&token).json(body).await;
        answer.assert_unprocessable();
        answer.json()["error"]["fields"].clone()
    };
    let fields = refused(json!({ "hostname": "web", "port": 0,
        "forwards": [{ "local_port": 0, "remote_host": "db", "remote_port": 70000 }] }))
    .await;
    for field in ["port", "forwards.0.local_port", "forwards.0.remote_port"] {
        assert_eq!(
            fields[field][0], "A port is a number from 1 to 65535.",
            "{field}: {fields}"
        );
    }
    let fields = refused(json!({ "hostname": "" })).await;
    assert_eq!(
        fields["hostname"][0],
        "Give the host name or IP address to connect to."
    );
    let fields = refused(json!({ "hostname": "web", "forwards": [
        { "local_port": 8080, "remote_host": "a", "remote_port": 80 },
        { "local_port": 8080, "remote_host": "b", "remote_port": 81 },
    ] }))
    .await;
    assert_eq!(
        fields["forwards.1.local_port"][0],
        "Each forward needs its own local port."
    );
    let fields = refused(json!({ "hostname": "web", "os": "linux\u{7}" })).await;
    assert!(fields.get("os").is_some());
    let fields =
        refused(json!({ "hostname": "web", "options": { "ConnectTimeout": "0600" } })).await;
    assert!(
        fields.get("options.ConnectTimeout").is_some(),
        "no leading zeros"
    );

    app.post("/api/hosts")
        .token(&token)
        .json(json!({ "name": "  web  ", "group": "  Prod ", "hostname": "web" }))
        .await
        .assert_created()
        .assert_json(json!({ "name": "web", "group": "Prod" }));
}

#[laravel::test]
async fn a_key_or_jump_host_gone_between_the_checks_and_the_save_is_a_worded_conflict(
    app: Application,
) {
    use app::hosts::{Draft, create, edit};
    use app::models::{AuthKind, Host};

    let token = token(&app).await;
    let web = app
        .post("/api/hosts")
        .token(&token)
        .json(json!({ "hostname": "web" }))
        .await
        .json();
    // As the save sees it after another device deleted what the checks found.
    let draft = |name: &str, key_id: Option<&str>, jump_host_id: Option<&str>| Draft {
        name: name.into(),
        group: None,
        user: None,
        hostname: "web".into(),
        port: 22,
        auth: if key_id.is_some() {
            AuthKind::Key
        } else {
            AuthKind::Agent
        },
        key_id: key_id.map(Into::into),
        jump_host_id: jump_host_id.map(Into::into),
        jump_host: None,
        forwards: vec![],
        options: Default::default(),
        projects: vec![],
        notes: None,
        os: None,
        password: None,
    };
    let conflict = |error: laravel::Error| {
        assert_eq!(error.status().as_u16(), 409, "{error}");
        error.to_string()
    };
    let made = create(vec![draft("x", None, Some("hst_gone"))]).await;
    assert!(conflict(made.unwrap_err()).contains("deleted just now"));
    let mut host = Host::find(web["id"].as_str().unwrap())
        .await
        .unwrap()
        .unwrap();
    let edited = edit(&mut host, draft("web", Some("key_gone"), None)).await;
    assert!(conflict(edited.unwrap_err()).contains("deleted just now"));
    let taken = create(vec![draft("web", None, None)]).await;
    assert!(conflict(taken.unwrap_err()).contains("took that name"));
}
