//! The Brain's record (B1): a machine streams a session's rows; when a turn ends Core indexes
//! what was said, and the app, the CLI and the session's own search tool find it: by its words,
//! and with the model (here the tests' stand-in, `BRAIN_MODEL=words`) by what it means.
#![allow(clippy::unwrap_used)]

use std::time::Duration;

use ainkrad_protocol::link::Down;
use app::models::Kind;
use laravel::db::{self, col};
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/sessions.rs"]
mod sessions;
use sessions::{Socket, linked, next, paired, start, up};

fn chunk(text: &str) -> Value {
    json!({ "kind": "acp", "data": { "sessionUpdate": "agent_message_chunk", "content": { "type": "text", "text": text } } })
}

fn typed(text: &str) -> Value {
    json!({ "kind": "user", "data": { "text": text } })
}

fn turn_end() -> Value {
    json!({ "kind": "turn_end", "data": { "stop_reason": "end_turn" } })
}

/// Streams `rows` as the session's next rows, from `first`, and reads Core's ack.
async fn said(machine: &mut Socket, session: &str, first: u64, rows: &[Value]) {
    let events: Vec<Value> = (rows.iter().zip(first..))
        .map(|(row, seq)| json!({ "seq": seq, "at": laravel::now().timestamp(), "kind": row["kind"], "data": row["data"] }))
        .collect();
    up(
        machine,
        json!({ "t": "session.events", "session_id": session, "events": events }),
    )
    .await;
    assert!(matches!(next(machine).await, Down::Ack(_)));
}

async fn search(app: &Application, token: &str, query: &str) -> Vec<Value> {
    let found = app
        .get(format!("/api/brain/record?{query}"))
        .token(token)
        .await;
    found.assert_ok();
    found.json().as_array().unwrap().clone()
}

/// The search's hits once there are some: a turn is indexed just after its rows are acked.
async fn found(app: &Application, token: &str, query: &str) -> Vec<Value> {
    for _ in 0..100 {
        let hits = search(app, token, query).await;
        if !hits.is_empty() {
            return hits;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("nothing found for {query}");
}

#[laravel::test]
async fn a_finished_turn_is_found_by_what_was_said(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({})).await;

    let turn = [
        typed("Use pnpm in this repo, never npm"),
        chunk("Understood, switching to pn"),
        chunk("pm for the install."),
    ];
    said(&mut machine, &id, 1, &turn).await;
    // The turn hasn't ended: nothing of it is in the record yet.
    assert_eq!(search(&app, &token, "q=pnpm").await, Vec::<Value>::new());

    said(&mut machine, &id, 4, &[turn_end()]).await;
    let hits = found(&app, &token, "q=pnpm").await;
    // The person's own words come first, then the agent's message with its chunks joined.
    let origins: Vec<&str> = hits.iter().map(|h| h["origin"].as_str().unwrap()).collect();
    assert_eq!(origins, ["typed", "agent"]);
    assert_eq!(hits[0]["session_id"], id.as_str());
    assert_eq!(hits[0]["seq"], 1);
    assert_eq!(hits[0]["snippet"], "Use pnpm in this repo, never npm");
    assert_eq!(hits[0]["ranges"], json!([[4, 8]]));
    assert_eq!(
        hits[1]["snippet"],
        "Understood, switching to pnpm for the install."
    );

    let project = hits[0]["project_id"].as_str().unwrap();
    let here = search(&app, &token, &format!("q=pnpm&project={project}")).await;
    assert_eq!(here.len(), 2);
    let elsewhere = search(&app, &token, "q=pnpm&project=prj_other").await;
    assert_eq!(elsewhere, Vec::<Value>::new());

    assert_eq!(search(&app, &token, "q=pnpm&limit=1").await.len(), 1);
    // A limit outside 1 to 50 is dropped and the default of 20 applies: the query string is
    // lenient about anything that has a default, and strict about `q`.
    for outside in ["0", "51", "many"] {
        let hits = search(&app, &token, &format!("q=pnpm&limit={outside}")).await;
        assert_eq!(hits.len(), 2, "limit={outside}");
    }
    app.get(format!("/api/brain/record?q={}", "p".repeat(201)))
        .token(&token)
        .await
        .assert_status(400);

    app.get("/api/brain/record")
        .token(&token)
        .await
        .assert_status(400);
}

#[laravel::test]
async fn a_session_searches_its_own_project_unless_it_asks_for_everywhere(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let first = start(&app, &mut machine, &token, json!({})).await;
    let second = start(&app, &mut machine, &token, json!({})).await;
    let turn = [typed("Deploys go through the staging box"), turn_end()];
    said(&mut machine, &first, 1, &turn).await;
    found(&app, &token, "q=staging").await;

    let ask = async |session: &str, query: &str| {
        app.get(format!("/api/runner/brain/record?{query}"))
            .token(&runner_token)
            .header("x-ainkrad-session", session)
            .await
    };
    assert_eq!(
        ask(&first, "q=staging").await.json()[0]["session_id"],
        first.as_str()
    );
    // The second session is in another project.
    assert_eq!(ask(&second, "q=staging").await.json(), json!([]));
    let everywhere = ask(&second, "q=staging&everywhere=true").await.json();
    assert_eq!(everywhere[0]["session_id"], first.as_str());
    // Only a session of this machine may search.
    ask("ses_unknown", "q=staging").await.assert_forbidden();
    app.get("/api/runner/brain/record?q=staging")
        .token(&token)
        .await
        .assert_unauthorized();
}

#[laravel::test]
async fn a_deleted_session_leaves_the_record_and_catch_up_fills_it_again(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({})).await;
    let ended = json!({ "kind": "state", "data": { "state": "ended" } });
    said(
        &mut machine,
        &id,
        1,
        &[typed("Rotate the signing key"), ended],
    )
    .await;
    found(&app, &token, "q=signing").await;

    // Sessions from before the record existed, or whose indexing failed, are caught up.
    db::table("brain_record")
        .filter(col("session_id").eq(id.as_str()))
        .delete()
        .await
        .unwrap();
    db::query!("UPDATE sessions SET recorded_through = 0")
        .update()
        .await
        .unwrap();
    assert_eq!(search(&app, &token, "q=signing").await, Vec::<Value>::new());
    app::brain::record::catch_up().await.unwrap();
    assert_eq!(search(&app, &token, "q=signing").await.len(), 1);
    // A second pass adds nothing.
    app::brain::record::catch_up().await.unwrap();
    assert_eq!(search(&app, &token, "q=signing").await.len(), 1);

    let path = format!("/api/sessions/{id}");
    app.delete(&path).token(&token).await.assert_no_content();
    assert_eq!(search(&app, &token, "q=signing").await, Vec::<Value>::new());
    app.post(format!("{path}/restore"))
        .token(&token)
        .await
        .assert_ok();
    assert_eq!(search(&app, &token, "q=signing").await.len(), 1);
}

/// The record's status once `ready` holds: the model reads a turn just after it is indexed.
async fn status(app: &Application, token: &str, ready: impl Fn(&Value) -> bool) -> Value {
    for _ in 0..100 {
        let status = app.get("/api/brain").token(token).await.json();
        if ready(&status) {
            return status;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the record never got there");
}

#[laravel::test]
async fn with_the_model_a_search_finds_what_was_meant(app: Application) {
    app::brain::meaning::start().await.unwrap();
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({})).await;
    let rule = "Always rotate the release signing key before the certificate expires";
    let ran = json!({ "kind": "acp", "data": { "sessionUpdate": "tool_call", "toolCallId": "t1", "kind": "execute", "title": "make release" } });
    said(&mut machine, &id, 1, &[typed(rule), ran, turn_end()]).await;
    // The prompt got a vector; the tool call is found by its words only.
    let read = status(&app, &token, |status| status["embedded"] == 1).await;
    assert_eq!(read["model"], "words");
    assert_eq!(read["messages"], 2);

    // Not every word is there, so words alone find nothing: the meaning does.
    let reworded = format!("q={rule} soon").replace(' ', "%20");
    let hits = search(&app, &token, &reworded).await;
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0]["origin"], "typed");
    assert_eq!(hits[0]["session_id"], id.as_str());
    // Something else entirely is still nothing.
    let other = search(&app, &token, "q=deploy%20through%20the%20staging%20box").await;
    assert_eq!(other, Vec::<Value>::new());
    // A later prompt holds every word of the rule among many others: the words find it, and as
    // the newer of the two they would put it first; its meaning is far off. Found by both, the
    // rule itself comes first.
    let noise: Vec<String> = (0..60).map(|n| format!("unrelated{n}")).collect();
    let buried = format!("{rule} {}", noise.join(" "));
    said(&mut machine, &id, 4, &[typed(&buried), turn_end()]).await;
    status(&app, &token, |status| status["embedded"] == 2).await;
    let hits = search(&app, &token, &format!("q={rule}").replace(' ', "%20")).await;
    let found: Vec<u64> = hits.iter().filter_map(|hit| hit["seq"].as_u64()).collect();
    assert_eq!(found, [1, 4]);
}

#[laravel::test]
async fn saying_the_same_again_in_a_later_session_is_counted(app: Application) {
    app::brain::meaning::start().await.unwrap();
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let first = start(&app, &mut machine, &token, json!({})).await;
    let second = start(&app, &mut machine, &token, json!({})).await;
    let ask = "review all changes then fix any findings and open the pull requests";
    let turn = [typed(ask), typed("go ahead"), turn_end()];
    said(&mut machine, &first, 1, &turn).await;
    status(&app, &token, |status| status["embedded"] == 2).await;
    // The same wish in other words, and a two-word reply that repeats nothing.
    let again = [typed(&format!("{ask} now")), typed("go ahead"), turn_end()];
    said(&mut machine, &second, 1, &again).await;
    let counted = status(&app, &token, |status| status["embedded"] == 4).await;
    assert_eq!(
        counted["weeks"],
        json!([{ "week": counted["weeks"][0]["week"], "typed": 4, "repeated": 1 }])
    );
}

#[laravel::test]
async fn what_was_pasted_into_a_prompt_is_kept_apart_from_what_was_typed(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    // The first prompt, with the log line it carries marked as pasted.
    let first = "Why does this fail?\nerror: lockfile is frozen";
    let id = start(
        &app,
        &mut machine,
        &token,
        json!({ "prompt": first, "pasted": [[20, 45]] }),
    )
    .await;
    said(&mut machine, &id, 1, &[typed(first), turn_end()]).await;
    let hits = found(&app, &token, "q=lockfile").await;
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0]["origin"], "pasted");
    assert_eq!(hits[0]["snippet"], "error: lockfile is frozen");
    assert_eq!(search(&app, &token, "q=fail").await[0]["origin"], "typed");

    // A follow-up the same way: the machine sends it back word for word.
    let next_prompt = "Now this one: warning: peer dependency unmet";
    app.post(format!("/api/sessions/{id}/prompt"))
        .token(&token)
        .json(json!({ "text": next_prompt, "pasted": [[14, 44]] }))
        .await
        .assert_status(202);
    assert!(matches!(
        next(&mut machine).await,
        Down::SessionPrompt { .. }
    ));
    said(&mut machine, &id, 3, &[typed(next_prompt), turn_end()]).await;
    let hits = found(&app, &token, "q=peer%20dependency").await;
    assert_eq!(hits[0]["origin"], "pasted");
    assert_eq!(hits[0]["seq"], 3);
    // The same row's typed part is its own hit.
    let typed_part = search(&app, &token, "q=%22now%20this%20one%22").await;
    assert_eq!(
        (
            typed_part[0]["origin"].as_str(),
            typed_part[0]["seq"].as_u64()
        ),
        (Some("typed"), Some(3))
    );

    // More ranges than a prompt can have are refused.
    let many: Vec<[u64; 2]> = (0..101).map(|at| [at, at + 1]).collect();
    app.post(format!("/api/sessions/{id}/prompt"))
        .token(&token)
        .json(json!({ "text": "x", "pasted": many }))
        .await
        .assert_status(422);
}
