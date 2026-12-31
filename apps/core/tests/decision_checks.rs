//! What the person does to the record after the fact: checking a decision that acted without
//! asking, and old decisions nobody checked going away.
#![allow(clippy::unwrap_used)]

#[path = "support/sessions.rs"]
mod sessions;
#[path = "support/suggestions.rs"]
mod suggestions;

use ainkrad_protocol::link::Down;
use app::models::Kind;
use laravel::db;
use laravel::testing::prelude::*;
use serde_json::Value;
use sessions::{Socket, account, acting, linked_with, next, paired, project};
use suggestions::list;

const KIND: &str = "session.model";

/// An app and a linked machine whose claude offers two models.
async fn ready(app: &Application) -> (String, Socket) {
    let (token, _) = paired(app, Kind::App).await;
    let (runner_token, _) = paired(app, Kind::Runner).await;
    account(app, &token, "first@example.com").await;
    let models = json!([{ "id": "claude-sonnet-5", "name": "Sonnet" }, { "id": "claude-opus-5", "name": "Opus" }]);
    let agents =
        json!([{ "id": "claude", "name": "Claude Code", "ready": true, "models": models }]);
    (token.clone(), linked_with(app, &runner_token, agents).await)
}

/// Starts a session on Auto; its id.
async fn on_auto(app: &Application, token: &str, machine: &mut Socket) -> String {
    let body = json!({ "project_id": project(app, token).await, "agent": "claude", "prompt": "Fix login" });
    let created = app.post("/api/sessions").token(token).json(body).await;
    created.assert_created();
    assert!(matches!(next(machine).await, Down::SessionStart(_)));
    created.json()["id"].as_str().unwrap().to_owned()
}

async fn newest(app: &Application, token: &str) -> Value {
    list(app, token, &format!("/api/decisions?kind={KIND}")).await[0].clone()
}

/// The person answers `decision` with `chosen`; the response's status and body.
async fn answer(app: &Application, token: &str, decision: &Value, chosen: &str) -> (u16, Value) {
    let path = format!("/api/decisions/{}/answer", decision["id"].as_str().unwrap());
    let answered = (app.post(path).token(token)).json(json!({ "chosen": chosen }));
    let answered = answered.await;
    (answered.status().as_u16(), answered.json())
}

#[laravel::test]
async fn a_decision_that_acted_can_be_checked_by_the_person_once(app: Application) {
    let (token, mut machine) = ready(&app).await;
    acting(&app, &token, KIND).await;
    let session = on_auto(&app, &token, &mut machine).await;
    let acted = newest(&app, &token).await;
    assert_eq!(
        (&acted["subject"], &acted["level"]),
        (&json!(session), &json!("act"))
    );
    assert_eq!(
        (&acted["chosen"], acted.get("asked")),
        (&json!("claude-opus-5"), None)
    );

    // "This was wrong": what happened stays, and the kind's evidence has one more check.
    let (status, checked) = answer(&app, &token, &acted, "claude-sonnet-5").await;
    assert_eq!(status, 200);
    assert_eq!(
        (&checked["asked"], &checked["right"]),
        (&json!("spot"), &json!(false))
    );
    assert_eq!(
        (&checked["chosen"], &checked["answer"]),
        (&json!("claude-opus-5"), &json!("claude-sonnet-5"))
    );
    let kinds = list(&app, &token, "/api/decision-kinds").await;
    let kind = kinds.iter().find(|kind| kind["id"] == KIND).unwrap();
    assert_eq!(
        (&kind["evidence"]["checked"], &kind["evidence"]["right"]),
        (&json!(60), &json!(59))
    );
    // 59 of 60 no longer proves 95%: it asks again.
    assert_eq!(
        (&kind["level"], &kind["back"]["why"]),
        (
            &json!("suggest"),
            &json!("A check showed it wrong too often.")
        )
    );

    // Once: a second answer is refused.
    assert_eq!(answer(&app, &token, &acted, "claude-opus-5").await.0, 409);
}

#[laravel::test]
async fn a_decision_that_only_watched_cant_be_answered(app: Application) {
    let (token, mut machine) = ready(&app).await;
    on_auto(&app, &token, &mut machine).await;
    let watched = newest(&app, &token).await;
    assert_eq!(watched["level"], "watch");
    assert_eq!(
        answer(&app, &token, &watched, "claude-sonnet-5").await.0,
        409
    );
}

#[laravel::test]
async fn old_decisions_nobody_checked_go_away(app: Application) {
    let (token, mut machine) = ready(&app).await;
    // 59 checked ones, and a session's own: its model (acted), its machine and its account.
    acting(&app, &token, KIND).await;
    on_auto(&app, &token, &mut machine).await;
    let all = async || list(&app, &token, "/api/decisions?limit=500").await;
    let before = all().await.len();
    app::decisions::prune().await.unwrap();
    assert_eq!(all().await.len(), before, "nothing is old yet");

    // What the rules read later stays too: an answer the person gave that checked nothing (a
    // command they refused), and a session that got stuck on its model.
    let answered = db::query!(
        "UPDATE decisions SET answer = chosen WHERE kind = 'session.machine' AND subject IS NOT NULL"
    );
    let answered = answered.update().await.unwrap();
    let stuck = db::query!(
        "UPDATE decisions SET facts = facts || jsonb_build_object('stuck_on', 'claude-sonnet-5')
         WHERE kind = 'session.account' AND subject IS NOT NULL"
    );
    let stuck = stuck.update().await.unwrap();
    assert!(answered > 0 && stuck > 0);

    db::query!("UPDATE decisions SET created_at = created_at - interval '91 days'")
        .update()
        .await
        .unwrap();
    app::decisions::prune().await.unwrap();
    let left = all().await;
    let kept = usize::try_from(answered + stuck).unwrap();
    assert_eq!(
        left.len(),
        59 + kept,
        "the checked ones are their kind's evidence"
    );
    let checked = left.iter().filter(|decision| decision["right"] == true);
    assert_eq!(checked.count(), 59);
    assert!(
        left.iter()
            .all(|decision| decision["kind"] != KIND || decision["right"] == true)
    );
}
