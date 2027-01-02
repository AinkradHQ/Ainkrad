//! What the person does to the record after the fact: checking a decision that acted without
//! asking, and old decisions nobody checked going away. And what checks a pick without an
//! answer: a machine the person asked for over it; while a pick between equal options is never
//! hidden to be checked. And how sure a kind must be before it may act, which the person sets.
#![allow(clippy::unwrap_used)]

#[path = "support/sessions.rs"]
mod sessions;
#[path = "support/suggestions.rs"]
mod suggestions;

use ainkrad_protocol::link::Down;
use app::models::Kind;
use laravel::db;
use laravel::lottery::Lottery;
use laravel::testing::prelude::*;
use serde_json::Value;
use sessions::{Socket, account, acting, acting_on, linked, linked_with, next, paired, project};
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

/// An app, one account, and two linked machines with a free slot each; the app's token, the
/// machines' ids and their links.
async fn two_machines(app: &Application) -> (String, [String; 2], [Socket; 2]) {
    let (token, _) = paired(app, Kind::App).await;
    let (first_token, first) = paired(app, Kind::Runner).await;
    let (second_token, second) = paired(app, Kind::Runner).await;
    account(app, &token, "first@example.com").await;
    let links = [
        linked(app, &first_token).await,
        linked(app, &second_token).await,
    ];
    (token, [first, second], links)
}

/// Posts a claude session with `extra` in its body; the session.
async fn post(app: &Application, token: &str, extra: Value) -> Value {
    let mut body = json!({ "project_id": project(app, token).await, "agent": "claude", "prompt": "Fix login" });
    (body.as_object_mut().unwrap()).extend(extra.as_object().unwrap().clone());
    let created = app.post("/api/sessions").token(token).json(body).await;
    created.assert_created();
    created.json()
}

/// The project needs Go: the machine that has it is picked over the one with more free slots,
/// also when its own slot is taken. Without such a machine, free slots decide again.
#[laravel::test]
async fn a_machine_with_the_projects_tools_is_picked_first(app: Application) {
    let (token, [bare, equipped], _links) = two_machines(&app).await;
    db::query!("UPDATE devices SET tools = '[\"git\"]', slots = 4 WHERE id = {bare}")
        .update()
        .await
        .unwrap();
    db::query!("UPDATE devices SET tools = '[\"git\", \"go\"]' WHERE id = {equipped}")
        .update()
        .await
        .unwrap();
    let project = project(&app, &token).await;
    (app.patch(format!("/api/projects/{project}")).token(&token))
        .json(json!({ "needs": ["go"] }))
        .await
        .assert_ok();
    let start = async || {
        let body =
            json!({ "project_id": project, "agent": "claude", "prompt": "Run the Go tests" });
        let created = app.post("/api/sessions").token(&token).json(body).await;
        created.assert_created();
        created.json()["runner_id"].clone()
    };

    assert_eq!(start().await, json!(equipped));
    let made = list(&app, &token, "/api/decisions?kind=session.machine").await[0].clone();
    let scores = |id: &str| {
        let candidates = made["candidates"].as_array().unwrap();
        candidates.iter().find(|c| c["id"] == id).unwrap()["scores"][0].clone()
    };
    assert_eq!(scores(&bare), json!({ "name": "has_tools", "value": 0 }));
    assert_eq!(
        scores(&equipped),
        json!({ "name": "has_tools", "value": 1 })
    );
    // Its only slot is held now, and it is still the only machine that can run Go.
    assert_eq!(start().await, json!(equipped));
    db::query!("UPDATE devices SET tools = '[\"git\"]' WHERE id = {equipped}")
        .update()
        .await
        .unwrap();
    assert_eq!(start().await, json!(bare));
}

/// At the level the kind starts at, too.
#[laravel::test]
async fn a_machine_short_of_memory_is_not_picked_over_one_with_enough(app: Application) {
    let (token, [short, enough], _links) = two_machines(&app).await;
    db::query!("UPDATE devices SET low_memory = true, slots = 4 WHERE id = {short}")
        .update()
        .await
        .unwrap();
    assert_eq!(
        post(&app, &token, json!({})).await["runner_id"],
        json!(enough)
    );
}

#[laravel::test]
async fn a_machine_asked_for_over_the_pick_counts_against_the_pick(app: Application) {
    let (token, [first, second], _links) = two_machines(&app).await;
    // One session holds a machine's only slot: the rules send the next one to the other.
    let held = post(&app, &token, json!({})).await["runner_id"].clone();
    let other = if held == json!(first) { second } else { first };
    post(&app, &token, json!({ "runner_id": held })).await;

    let machine = "/api/decisions?kind=session.machine";
    let made = list(&app, &token, machine).await[0].clone();
    assert_eq!(
        (&made["decider"], &made["chosen"], &made["pick"]),
        (&json!("human"), &held, &json!(other))
    );
    assert_eq!(
        made["right"], false,
        "their own choice says the pick was wrong"
    );
    let kinds = app.get("/api/decision-kinds").token(&token).await.json();
    assert_eq!(
        (
            &kinds[0]["evidence"]["checked"],
            &kinds[0]["evidence"]["right"]
        ),
        (&json!(1), &json!(0))
    );

    // Asking for the pick itself says nothing: it may be a default, sent with every session.
    post(&app, &token, json!({ "runner_id": other })).await;
    let agreed = list(&app, &token, machine).await[0].clone();
    assert_eq!(agreed["decider"], "human");
    assert!(agreed.get("right").is_none());
}

#[laravel::test]
async fn a_pick_between_equal_options_is_never_asked_blind(app: Application) {
    let (token, _, _links) = two_machines(&app).await;
    let suggest = (app
        .patch("/api/decision-kinds/session.machine")
        .token(&token))
    .json(json!({ "level": "suggest" }));
    suggest.await.assert_ok();
    // The draw that hides a pick: between two machines that score the same it isn't taken.
    Lottery::always_win();
    post(&app, &token, json!({})).await;
    let tied = list(&app, &token, "/api/decisions?kind=session.machine").await[0].clone();
    assert_eq!(
        (&tied["asked"], &tied["open"]),
        (&json!("suggest"), &json!(true))
    );
}

#[laravel::test]
async fn the_person_sets_how_sure_a_kind_must_be_and_raising_it_takes_acting_back(
    app: Application,
) {
    let (token, _) = paired(&app, Kind::App).await;
    let target = |percent: u32| {
        (app.patch("/api/autonomy").token(&token)).json(json!({ "target": percent }))
    };
    let bar = |kinds: &Value, index: usize| {
        let evidence = &kinds[index]["evidence"];
        (evidence["target"].clone(), evidence["needed"].clone())
    };
    assert_eq!(
        app.get("/api/autonomy").token(&token).await.json()["target"],
        95
    );
    target(85).await.assert_status(422);
    let lowered = target(80).await;
    lowered.assert_ok();
    assert_eq!(lowered.json()["target"], 80);
    let kinds = app.get("/api/decision-kinds").token(&token).await.json();
    assert_eq!(bar(&kinds, 0), (json!(80), json!(14)));
    // A session's requests keep the full bar: what is answered there runs unasked.
    assert_eq!(
        (&kinds[3]["id"], bar(&kinds, 3)),
        (&json!("ask.permission"), (json!(95), json!(59)))
    );

    // Fourteen clean checks are enough at 80; at 95 again they aren't, and it asks again.
    acting_on(&app, &token, "session.machine", 14).await;
    target(95).await.assert_ok();
    let kinds = app.get("/api/decision-kinds").token(&token).await.json();
    assert_eq!(
        (
            &kinds[0]["level"],
            &kinds[0]["back"]["why"],
            &kinds[0]["evidence"]["ready"]
        ),
        (
            &json!("suggest"),
            &json!("You raised how sure it must be."),
            &json!(false)
        )
    );
}
