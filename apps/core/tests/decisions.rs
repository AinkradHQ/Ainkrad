//! The decision record: a new AI Session's machine and account are decided by rules, recorded
//! with every option's fate, and compared at watch with the code from before. A kind's level
//! says how far it is trusted: it asks the person at suggest, and acts only on evidence.
#![allow(clippy::unwrap_used)]

#[path = "support/sessions.rs"]
mod support;

use ainkrad_protocol::link::Down;
use app::models::{Decision, Kind, Level};
use laravel::db::Json;
use laravel::lottery::Lottery;
use laravel::model::create;
use laravel::testing::TestResponse;
use laravel::testing::prelude::*;
use serde_json::Value;
use support::*;

/// The newest decision of `kind`.
async fn decision(app: &Application, token: &str, kind: &str) -> Value {
    let listed = app
        .get(format!("/api/decisions?kind={kind}"))
        .token(token)
        .await;
    listed.assert_ok();
    listed.json()[0].clone()
}

/// Sets both kinds to `level`.
async fn level(app: &Application, token: &str, level: &str) {
    for kind in ["session.machine", "session.account"] {
        let changed = app
            .patch(format!("/api/decision-kinds/{kind}"))
            .token(token)
            .json(json!({ "level": level }))
            .await;
        changed.assert_ok();
        assert_eq!(changed.json()["level"], level);
    }
}

/// Gives both kinds 59 checked decisions the person agreed with: the least that lets them act.
async fn checked(times: usize) {
    for kind in ["session.machine", "session.account"] {
        for count in 0..times {
            create!(Decision {
                // Sorts before real ids, so the newest decision is still a real one.
                id: format!("dec_00_{kind}_{count}"),
                kind,
                subject: None::<String>,
                level: Level::Suggest,
                decider: "rules",
                rules: app::decisions::kind(kind).unwrap().rules,
                facts: json!({}),
                candidates: Json(vec![]),
                chosen: Some("a".to_owned()),
                pick: Some("a".to_owned()),
                blocked: None::<String>,
                expected: None::<String>,
                agrees: None::<bool>,
                asked: Some(app::models::Ask::Blind),
                open: false,
                correct: Some(true),
            })
            .await
            .unwrap();
        }
    }
}

/// Posts a claude session without reading its start; returns its id.
async fn post(app: &Application, token: &str) -> String {
    let body = json!({ "project_id": project(app, token).await, "agent": "claude", "prompt": "Fix login" });
    let created = app.post("/api/sessions").token(token).json(body).await;
    created.assert_created();
    created.json()["id"].as_str().unwrap().to_owned()
}

async fn answer(app: &Application, token: &str, decision: &Value, chosen: &str) -> TestResponse {
    app.post(format!(
        "/api/decisions/{}/answer",
        decision["id"].as_str().unwrap()
    ))
    .token(token)
    .json(json!({ "chosen": chosen }))
    .await
}

/// The token of the account the next start carries.
async fn started_with(machine: &mut Socket) -> String {
    let Down::SessionStart(start) = next(machine).await else {
        panic!("expected a start");
    };
    serde_json::to_string(&start.login).unwrap()
}

#[laravel::test]
async fn a_new_session_records_its_machine_and_account_at_watch(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, runner) = paired(&app, Kind::Runner).await;
    let (_, offline) = paired(&app, Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    account(&app, &token, "second@example.com").await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({})).await;

    let made = decision(&app, &token, "session.machine").await;
    assert_eq!(made["subject"], id);
    assert_eq!(
        (&made["level"], &made["decider"]),
        (&json!("watch"), &json!("rules"))
    );
    assert_eq!(
        (&made["chosen"], &made["expected"], &made["agrees"]),
        (&json!(runner), &json!(runner), &json!(true))
    );
    let candidates = made["candidates"].as_array().unwrap();
    let of = |id: &str| candidates.iter().find(|c| c["id"] == id).unwrap().clone();
    assert_eq!(
        of(&runner)["scores"],
        json!([
            { "name": "has_tools", "value": 1 },
            { "name": "has_memory", "value": 1 },
            { "name": "free_slots", "value": 1 },
            { "name": "ran_project", "value": 0 }
        ])
    );
    assert_eq!(of(&offline)["rejected"], "It is offline");
    assert!(made.get("facts").is_none(), "facts stay in Core");

    let made = decision(&app, &token, "session.account").await;
    assert_eq!(made["subject"], id);
    assert_eq!(
        (&made["chosen"], &made["agrees"]),
        (&json!(first), &json!(true))
    );
    assert_eq!(made["candidates"][0]["label"], "first@example.com");

    let events = app.get("/api/events").token(&token).await.json();
    let said: Vec<&Value> = events
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["kind"] == "decision.made")
        .collect();
    assert_eq!(said.len(), 2);
    assert_eq!(said[1]["data"]["kind"], "session.machine");
}

#[laravel::test]
async fn above_watch_the_rules_decide_what_happens(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, runner) = paired(&app, Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    level(&app, &token, "suggest").await;
    let mut machine = linked(&app, &runner_token).await;
    let id = start(&app, &mut machine, &token, json!({})).await;

    let session = app
        .get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(
        (&session["runner_id"], &session["login_id"]),
        (&json!(runner), &json!(first))
    );
    let made = decision(&app, &token, "session.machine").await;
    assert_eq!(
        (&made["level"], &made["chosen"], &made["open"]),
        (&json!("suggest"), &json!(runner), &json!(false))
    );
    assert!(made.get("agrees").is_none() && made.get("expected").is_none());
    assert!(made.get("asked").is_none(), "one option is nothing to ask");
}

#[laravel::test]
async fn a_machine_the_person_asked_for_is_their_decision(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, runner) = paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    let mut machine = linked(&app, &runner_token).await;
    start(&app, &mut machine, &token, json!({ "runner_id": runner })).await;

    let made = decision(&app, &token, "session.machine").await;
    assert_eq!(
        (&made["decider"], &made["chosen"], &made["agrees"]),
        (&json!("human"), &json!(runner), &json!(true))
    );
    // Kept beside the rules' pick, but not a check: it may be a default, sent with every session.
    assert_eq!(made["pick"], json!(runner));
    assert!(made.get("right").is_none());
    let kinds = app.get("/api/decision-kinds").token(&token).await.json();
    assert_eq!(kinds[0]["evidence"]["checked"], 0);
}

#[laravel::test]
async fn no_machine_is_refused_with_the_same_words_at_every_level(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    let body = json!({ "project_id": project(&app, &token).await, "agent": "claude", "prompt": "Fix login" });
    let words = "No machine is online. Join one, or start one that has joined.";

    let refused = app
        .post("/api/sessions")
        .token(&token)
        .json(body.clone())
        .await;
    refused.assert_status(422);
    assert_eq!(refused.json()["error"]["message"], words);
    let made = decision(&app, &token, "session.machine").await;
    assert_eq!(
        (&made["blocked"], &made["agrees"]),
        (&json!(words), &json!(true))
    );
    assert!(made.get("chosen").is_none());

    level(&app, &token, "suggest").await;
    let refused = app.post("/api/sessions").token(&token).json(body).await;
    refused.assert_status(422);
    assert_eq!(refused.json()["error"]["message"], words);
}

#[laravel::test]
async fn the_record_decides_the_same_again(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    let mut machine = linked(&app, &runner_token).await;
    start(&app, &mut machine, &token, json!({})).await;

    app.command("decisions:replay")
        .await
        .assert_successful()
        .assert_output_contains("session.machine: 1 decided again, 0 differ")
        .assert_output_contains("session.account: 1 decided again, 0 differ");
}

#[laravel::test]
async fn kinds_start_low_and_act_only_on_evidence(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let kinds = app.get("/api/decision-kinds").token(&token).await.json();
    let nothing = json!({ "checked": 0, "right": 0, "at_least": 0, "blind": 0, "spot": 0, "needed": 59, "target": 95, "ready": false });
    assert_eq!(
        kinds,
        json!([
            { "id": "session.machine", "title": "Which machine an AI Session runs on", "level": "watch", "evidence": nothing, "spot_in": 10 },
            { "id": "session.account", "title": "Which account an AI Session uses", "level": "watch", "evidence": nothing, "spot_in": 10 },
            { "id": "session.model", "title": "Which model an AI Session gets on Auto", "level": "watch", "evidence": nothing, "spot_in": 10 },
            { "id": "ask.permission", "title": "Whether a session's request is allowed for you", "level": "suggest", "evidence": nothing, "spot_in": 10 },
            // Its pick is a sentence only the person can judge: it starts by asking.
            { "id": "brain.keep", "title": "Which lessons the Brain keeps", "level": "suggest", "evidence": nothing, "spot_in": 10,
              "model": { "live": false, "agreed": { "right": 0, "of": 0 }, "pass": 95 } },
        ])
    );
    let act = || {
        app.patch("/api/decision-kinds/session.machine")
            .token(&token)
            .json(json!({ "level": "act" }))
    };
    let refused = act().await;
    refused.assert_status(422);
    assert_eq!(
        refused.json()["error"]["message"],
        "It needs 59 checked decisions and at least 95% right before it can act."
    );
    checked(58).await;
    act().await.assert_status(422);
    checked_more("session.machine").await;
    let trusted = act().await;
    trusted.assert_ok();
    assert_eq!(
        (
            &trusted.json()["level"],
            &trusted.json()["evidence"]["at_least"],
            &trusted.json()["evidence"]["ready"]
        ),
        (&json!("act"), &json!(95), &json!(true))
    );
    let missing = app
        .patch("/api/decision-kinds/nope")
        .token(&token)
        .json(json!({ "level": "suggest" }))
        .await;
    missing.assert_status(404);
}

/// One more checked decision of `kind`, after [`checked`].
async fn checked_more(kind: &str) {
    laravel::db::query!(
        "INSERT INTO decisions (id, kind, level, decider, rules, facts, candidates, open, correct, created_at, updated_at)
         SELECT 'dec_00_more', kind, level, decider, rules, facts, candidates, open, correct, created_at, updated_at
         FROM decisions WHERE kind = {kind} LIMIT 1"
    )
    .insert()
    .await
    .unwrap();
}

#[laravel::test]
async fn a_suggestion_holds_the_start_until_the_person_answers(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    let second = account(&app, &token, "second@example.com").await;
    level(&app, &token, "suggest").await;
    let mut machine = linked(&app, &runner_token).await;
    // Shown with the pick.
    Lottery::always_lose();
    let id = post(&app, &token).await;

    let asked = decision(&app, &token, "session.account").await;
    assert_eq!(
        (
            &asked["subject"],
            &asked["asked"],
            &asked["open"],
            &asked["pick"]
        ),
        (&json!(id), &json!("suggest"), &json!(true), &json!(first))
    );
    let open = app
        .get("/api/decisions?open=true")
        .token(&token)
        .await
        .json();
    assert_eq!(
        open.as_array().unwrap().len(),
        1,
        "one machine is nothing to ask"
    );

    answer(&app, &token, &asked, "nope")
        .await
        .assert_status(422);
    let answered = answer(&app, &token, &asked, &second).await;
    answered.assert_ok();
    // Changing a pick you were shown counts against it; agreeing with it would prove little.
    assert_eq!(
        (
            &answered.json()["chosen"],
            &answered.json()["answer"],
            &answered.json()["right"],
            &answered.json()["open"]
        ),
        (&json!(second), &json!(second), &json!(false), &json!(false))
    );
    // The first start the machine gets is the answered one: it wasn't sent before.
    assert!(
        started_with(&mut machine)
            .await
            .contains("token-second@example.com")
    );
    let session = app
        .get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(session["login_id"], second);
    answer(&app, &token, &asked, &second)
        .await
        .assert_status(409);
}

#[laravel::test]
async fn a_blind_answer_is_a_checked_decision(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    account(&app, &token, "second@example.com").await;
    level(&app, &token, "suggest").await;
    let mut machine = linked(&app, &runner_token).await;
    Lottery::always_win();
    post(&app, &token).await;

    let asked = decision(&app, &token, "session.account").await;
    assert_eq!(asked["asked"], "blind");
    let answered = answer(&app, &token, &asked, &first).await;
    assert_eq!(answered.json()["right"], true);
    assert!(
        started_with(&mut machine)
            .await
            .contains("token-first@example.com")
    );
    let kinds = app.get("/api/decision-kinds").token(&token).await.json();
    assert_eq!(
        (
            &kinds[1]["evidence"]["checked"],
            &kinds[1]["evidence"]["blind"],
            &kinds[1]["evidence"]["right"]
        ),
        (&json!(1), &json!(1), &json!(1))
    );
}

#[laravel::test]
async fn an_acting_kind_is_spot_checked_and_taken_back_when_wrong(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let first = account(&app, &token, "first@example.com").await;
    let second = account(&app, &token, "second@example.com").await;
    checked(59).await;
    level(&app, &token, "act").await;
    let mut machine = linked(&app, &runner_token).await;
    Lottery::always_win();
    // It acts: the start goes out at once, and the choice still goes to the person afterwards.
    post(&app, &token).await;
    assert!(
        started_with(&mut machine)
            .await
            .contains("token-first@example.com")
    );
    let spot = decision(&app, &token, "session.account").await;
    assert_eq!(
        (
            &spot["level"],
            &spot["asked"],
            &spot["open"],
            &spot["chosen"]
        ),
        (&json!("act"), &json!("spot"), &json!(true), &json!(first))
    );

    let answered = answer(&app, &token, &spot, &second).await;
    // What happened stays; the answer says it was wrong.
    assert_eq!(
        (
            &answered.json()["chosen"],
            &answered.json()["answer"],
            &answered.json()["right"]
        ),
        (&json!(first), &json!(second), &json!(false))
    );
    let kinds = app.get("/api/decision-kinds").token(&token).await.json();
    assert_eq!(
        (
            &kinds[1]["level"],
            &kinds[1]["back"]["why"],
            &kinds[1]["evidence"]["ready"]
        ),
        (
            &json!("suggest"),
            &json!("A check showed it wrong too often."),
            &json!(false)
        )
    );
    assert_eq!(kinds[0]["level"], "act", "the other kind is untouched");
}

#[laravel::test]
async fn pausing_autonomy_makes_an_acting_kind_ask_and_keeps_its_level(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    account(&app, &token, "second@example.com").await;
    checked(59).await;
    level(&app, &token, "act").await;
    let _machine = linked(&app, &runner_token).await;
    assert_eq!(
        app.get("/api/autonomy").token(&token).await.json(),
        json!({ "paused": false, "daily": 500, "budget_usd": 1.0, "asked": 0, "spent_usd": 0.0,
            "away": false, "away_after": 15, "away_edits": true, "away_stop": 3, "target": 95 })
    );
    let paused = app
        .patch("/api/autonomy")
        .token(&token)
        .json(json!({ "paused": true }))
        .await;
    paused.assert_ok();
    Lottery::always_lose();
    post(&app, &token).await;

    let asked = decision(&app, &token, "session.account").await;
    assert_eq!(
        (&asked["level"], &asked["asked"], &asked["open"]),
        (&json!("suggest"), &json!("suggest"), &json!(true))
    );
    let kinds = app.get("/api/decision-kinds").token(&token).await.json();
    assert_eq!(kinds[1]["level"], "act");
}

#[laravel::test]
async fn new_rules_take_an_acting_kind_back(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    // Trusted to act with rules that have changed since.
    app::settings::set(
        "decisions.session.account.trust",
        json!({ "level": "act", "rules": 0 }),
    )
    .await
    .unwrap();
    let mut machine = linked(&app, &runner_token).await;
    start(&app, &mut machine, &token, json!({})).await;

    let kinds = app.get("/api/decision-kinds").token(&token).await.json();
    assert_eq!(
        (&kinds[1]["level"], &kinds[1]["back"]["why"]),
        (&json!("suggest"), &json!("Its rules changed."))
    );
}

#[laravel::test]
async fn ending_a_held_session_closes_its_question(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    account(&app, &token, "second@example.com").await;
    level(&app, &token, "suggest").await;
    let _machine = linked(&app, &runner_token).await;
    let id = post(&app, &token).await;
    app.post(format!("/api/sessions/{id}/end"))
        .token(&token)
        .await
        .assert_successful();

    let open = app
        .get("/api/decisions?open=true")
        .token(&token)
        .await
        .json();
    assert_eq!(open, json!([]));
}

#[laravel::test]
async fn a_refused_session_leaves_no_question_behind(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (first_token, _) = paired(&app, Kind::Runner).await;
    let (second_token, _) = paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    let _first = linked(&app, &first_token).await;
    let _second = linked(&app, &second_token).await;
    let body = json!({ "project_id": project(&app, &token).await, "agent": "claude", "prompt": "Fix login", "branch": "fix/a" });
    let taken = app
        .post("/api/sessions")
        .token(&token)
        .json(body.clone())
        .await;
    taken.assert_created();
    level(&app, &token, "suggest").await;
    // Two machines to choose from, so the machine is asked about; then the branch is taken: refused.
    let refused = app.post("/api/sessions").token(&token).json(body).await;
    refused.assert_status(422);

    let asked = decision(&app, &token, "session.machine").await;
    assert!(asked.get("asked").is_some());
    assert_eq!(asked["open"], false);
    let open = app.get("/api/decisions?open=true").token(&token).await;
    assert_eq!(open.json().as_array().unwrap().len(), 0);
}

#[laravel::test]
async fn a_session_with_two_questions_starts_once_with_both_answers(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (first_token, first_runner) = paired(&app, Kind::Runner).await;
    let (second_token, _) = paired(&app, Kind::Runner).await;
    account(&app, &token, "first@example.com").await;
    let second = account(&app, &token, "second@example.com").await;
    level(&app, &token, "suggest").await;
    let mut first_machine = linked(&app, &first_token).await;
    let mut second_machine = linked(&app, &second_token).await;
    Lottery::always_lose();
    let id = post(&app, &token).await;

    let machine = decision(&app, &token, "session.machine").await;
    let account = decision(&app, &token, "session.account").await;
    assert_eq!(
        (&machine["open"], &account["open"]),
        (&json!(true), &json!(true))
    );
    // The machine the rules didn't pick: the start must go there, and nowhere before.
    let other = (machine["candidates"].as_array().unwrap().iter())
        .map(|candidate| candidate["id"].as_str().unwrap())
        .find(|candidate| Some(*candidate) != machine["pick"].as_str())
        .unwrap()
        .to_owned();
    answer(&app, &token, &account, &second).await.assert_ok();
    answer(&app, &token, &machine, &other).await.assert_ok();

    let chosen = match other == first_runner {
        true => &mut first_machine,
        false => &mut second_machine,
    };
    assert!(
        started_with(chosen)
            .await
            .contains("token-second@example.com")
    );
    let session = app
        .get(format!("/api/sessions/{id}"))
        .token(&token)
        .await
        .json();
    assert_eq!(
        (&session["runner_id"], &session["login_id"]),
        (&json!(other), &json!(second))
    );
}
