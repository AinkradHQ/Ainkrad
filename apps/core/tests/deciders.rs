//! Decision models: the owner keeps a catalog of them, each asked in its own way and never
//! shown its key again. A kind that has a question for a model gets one beside its rules first,
//! and the model's answer decides only once it got the kind's test cases right. The models are
//! fakes.
#![allow(clippy::unwrap_used)]

use app::models::{Decision, Level};
use laravel::db::{self, Json};
use laravel::http::client;
use laravel::model::create;
use laravel::testing::TestResponse;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/sessions.rs"]
mod sessions;
#[path = "support/suggestions.rs"]
mod suggestions;
use suggestions::{WRITER, lesson, list, ready, session, suggestions, writes};

const MODEL: &str = "models.test/v1/decisions";
/// A turn that corrects the agent: looked at, and lasting only if something says so.
const CORRECTION: &str = "no, we never deploy on a friday, i told you that already";

fn decider(name: &str) -> Value {
    json!({ "name": name, "shape": "state", "address": "https://models.test/v1/decisions",
            "model": "small-decider-1.3", "key": "sk-test-0123456789" })
}

async fn add(app: &Application, token: &str, body: Value) -> String {
    let added = app.post("/api/deciders").token(token).json(body).await;
    added.assert_ok();
    added.json()["id"].as_str().unwrap().to_owned()
}

/// A typed-decision answer: so sure of yes, at a cost.
fn sure(yes: f64) -> client::FakeResponse {
    client::response().json(json!({
        "answers": { "q": { "type": "noul", "noul": yes } },
        "usage": { "cost": 0.002 },
    }))
}

/// A model that reads the kind's test cases as their author did: what holds from now on.
fn reads_well(request: &client::Request) -> client::FakeResponse {
    let said = request.data()["state"]["said"].as_str().unwrap().to_owned();
    let lasting = [
        "always",
        "never",
        "prefer",
        "remember",
        "use pnpm",
        "decided",
        "tests go",
        "commit messages",
        "don't add",
    ];
    sure(if lasting.iter().any(|cue| said.contains(cue)) {
        0.96
    } else {
        0.03
    })
}

async fn keep_kind(app: &Application, token: &str) -> Value {
    let kinds = list(app, token, "/api/decision-kinds").await;
    (kinds.into_iter())
        .find(|kind| kind["id"] == "brain.keep")
        .unwrap()
}

async fn give(app: &Application, token: &str, body: Value) -> TestResponse {
    app.patch("/api/decision-kinds/brain.keep")
        .token(token)
        .json(body)
        .await
}

#[laravel::test]
async fn the_catalog_keeps_models_and_never_shows_a_key(app: Application) {
    let (token, _machine, _project) = ready(&app).await;
    for wrong in [
        json!({ "name": "", "shape": "state", "address": "https://models.test/v1/decisions", "model": "d-1" }),
        json!({ "name": "A", "shape": "state", "address": "models.test/v1/decisions", "model": "d-1" }),
        json!({ "name": "A", "shape": "state", "address": "https://models.test/v1/decisions", "model": " " }),
        json!({ "name": "A", "shape": "state", "address": "https://models.test/v1/decisions", "model": "d-latest" }),
        json!({ "name": "A", "shape": "letter", "address": "https://models.test/v1/decisions", "model": "d-1" }),
    ] {
        let refused = app.post("/api/deciders").token(&token).json(wrong).await;
        refused.assert_unprocessable();
    }

    let id = add(&app, &token, decider(" Small one ")).await;
    let listed = list(&app, &token, "/api/deciders").await;
    assert_eq!(
        listed,
        [
            json!({ "id": id, "name": "Small one", "shape": "state", "address": "https://models.test/v1/decisions",
                 "model": "small-decider-1.3", "key_set": true })
        ]
    );
    let stored = db::query!("SELECT key FROM deciders WHERE id = {id}")
        .scalar::<String>()
        .await
        .unwrap()
        .unwrap();
    assert!(!stored.contains("sk-test"));

    // Another name keeps the key; another address without a key forgets it.
    let mut renamed = decider("Renamed");
    renamed.as_object_mut().unwrap().remove("key");
    let changed = app
        .put(format!("/api/deciders/{id}"))
        .token(&token)
        .json(renamed.clone())
        .await;
    assert_eq!(changed.json()["key_set"], true);
    renamed["address"] = json!("https://other.test/v1/decisions");
    let moved = app
        .put(format!("/api/deciders/{id}"))
        .token(&token)
        .json(renamed)
        .await;
    assert_eq!(moved.json()["key_set"], false);

    app.delete(format!("/api/deciders/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    assert!(list(&app, &token, "/api/deciders").await.is_empty());
    app.delete(format!("/api/deciders/{id}"))
        .token(&token)
        .await
        .assert_not_found();
}

#[laravel::test]
async fn each_shape_is_asked_its_own_way_and_a_failure_is_kept_until_a_call_works(
    app: Application,
) {
    let (token, _machine, _project) = ready(&app).await;
    let state = add(&app, &token, decider("Typed")).await;
    let mut google = decider("Google");
    google["shape"] = json!("input");
    google["address"] = json!("https://google.test/v1beta/decisions");
    let input = add(&app, &token, google).await;
    let mut chat = decider("Chat");
    chat["shape"] = json!("chat");
    chat["address"] = json!("https://chat.test/v1/chat/completions");
    let chat = add(&app, &token, chat).await;
    let test = async |id: &str| {
        let tested = app
            .post(format!("/api/deciders/{id}/test"))
            .token(&token)
            .await;
        tested.assert_ok();
        tested.json()
    };

    let yes = json!({ "choices": [{ "message": { "content": "Yes." } }] });
    let http = client::fake()
        .with(MODEL, sure(0.99))
        .with("google.test/*", sure(0.9))
        .with("chat.test/*", client::response().json(yes));
    for id in [&state, &input, &chat] {
        assert_eq!(test(id).await["ok"], true);
    }
    let sent = http.sent();
    assert_eq!(sent[0].data()["model"], "small-decider-1.3");
    assert_eq!(sent[0].data()["state"]["said"], "Two plus two is four.");
    assert_eq!(sent[0].data()["questions"]["q"]["type"], "noul");
    assert!(sent[0].has_header("authorization", "Bearer sk-test-0123456789"));
    assert!(
        sent[1].data()["input"]
            .as_str()
            .unwrap()
            .contains("Two plus two")
    );
    assert!(sent[1].has_header("x-goog-api-key", "sk-test-0123456789"));
    assert!(
        sent[2].data()["messages"][0]["content"]
            .as_str()
            .unwrap()
            .ends_with("yes or no.")
    );
    drop(http);

    // A wrong answer, a refused key and an answer nobody can read are told apart.
    let answers = client::sequence()
        .push(sure(0.1))
        .push(client::response().status(401))
        .push(client::response().json(json!({ "answers": {} })))
        .push(sure(0.8));
    // A chat model's first word has to be yes or no, whole: prose that starts like one is no
    // answer, and costs what it says it cost all the same.
    let prose = |said: &str| {
        let message =
            json!({ "choices": [{ "message": { "content": said } }], "usage": { "cost": 0.5 } });
        client::response().json(message)
    };
    let prose = client::sequence()
        .push(prose("Not sure."))
        .push(prose("Yesterday, maybe"));
    let _http = client::fake()
        .with(MODEL, answers)
        .with("chat.test/*", prose);
    assert_eq!(
        test(&state).await["failed"],
        "It answered a plain question wrong."
    );
    assert_eq!(test(&state).await["failed"], "The model refused the key.");
    assert_eq!(
        list(&app, &token, "/api/deciders").await[0]["failed"],
        "The model refused the key."
    );
    assert_eq!(
        test(&state).await["failed"],
        "The model's answer couldn't be read."
    );
    assert_eq!(test(&state).await["ok"], true);
    assert_eq!(
        list(&app, &token, "/api/deciders").await[0].get("failed"),
        None
    );

    // What they were asked and what they said it cost is counted for the day.
    let autonomy = app.get("/api/autonomy").token(&token).await.json();
    assert_eq!(autonomy["asked"], 7);
    assert!((autonomy["spent_usd"].as_f64().unwrap() - 0.008).abs() < 1e-9);
    assert_eq!(
        (&autonomy["daily"], &autonomy["budget_usd"]),
        (&json!(500), &json!(1.0))
    );

    for _ in 0..2 {
        assert_eq!(
            test(&chat).await["failed"],
            "The model's answer couldn't be read."
        );
    }
    // A dollar a day is spent now (0.008 and twice 0.5): a try is refused, not asked.
    let refused = app
        .post(format!("/api/deciders/{chat}/test"))
        .token(&token)
        .await;
    refused.assert_status(422);
    assert_eq!(
        refused.json()["error"]["message"],
        "Decision models reached today's limit. Raise it in Settings, or try tomorrow."
    );
}

#[laravel::test]
async fn a_kinds_model_is_only_recorded_until_it_gets_the_kinds_cases_right(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let id = add(&app, &token, decider("Small one")).await;
    let none = give(&app, &token, json!({ "decider": "dcd_none" })).await;
    none.assert_not_found();
    let rules_only = app
        .patch("/api/decision-kinds/session.machine")
        .token(&token)
        .json(json!({ "decider": id }))
        .await;
    rules_only.assert_unprocessable();
    assert_eq!(
        keep_kind(&app, &token).await["model"],
        json!({ "live": false, "agreed": { "right": 0, "of": 0 }, "pass": 95 })
    );

    // Beside the rules: it says no, the rules still propose the lesson, and its answer is kept.
    give(&app, &token, json!({ "decider": id }))
        .await
        .assert_ok();
    {
        let _http = client::fake()
            .with(MODEL, sure(0.2))
            .with(WRITER, writes(lesson("Never deploy on a Friday")));
        session(&app, &mut machine, &token, &project, CORRECTION).await;
    }
    let made = list(&app, &token, "/api/decisions?kind=brain.keep").await;
    assert_eq!(
        (&made[0]["decider"], &made[0]["chosen"]),
        (&json!("rules"), &json!("keep"))
    );
    assert_eq!(
        made[0]["model"],
        json!({ "name": "Small one", "model": "small-decider-1.3", "yes": 20, "live": false })
    );
    // The person keeps it: the model had said no, so it didn't agree.
    let answer = json!({ "chosen": "keep" });
    let kept = app.post(format!(
        "/api/decisions/{}/answer",
        made[0]["id"].as_str().unwrap()
    ));
    kept.token(&token).json(answer).await.assert_ok();
    assert_eq!(
        keep_kind(&app, &token).await["model"]["agreed"],
        json!({ "right": 0, "of": 1 })
    );

    // It may decide only after the kind's cases: a model that says yes to everything fails them.
    {
        let _http = client::fake().with(MODEL, sure(0.9));
        let refused = give(&app, &token, json!({ "decider": id, "live": true })).await;
        refused.assert_unprocessable();
        assert!(
            refused.json()["error"]["message"]
                .as_str()
                .unwrap()
                .contains("10 of this kind's 20 test cases")
        );
    }
    let model = keep_kind(&app, &token).await["model"].clone();
    assert_eq!(
        (&model["live"], &model["tried"]),
        (&json!(false), &json!({ "right": 10, "of": 20 }))
    );

    {
        let _http = client::fake().with(MODEL, reads_well);
        give(&app, &token, json!({ "decider": id, "live": true }))
            .await
            .assert_ok();
    }
    let model = keep_kind(&app, &token).await["model"].clone();
    assert_eq!(
        (&model["live"], &model["tried"]),
        (&json!(true), &json!({ "right": 20, "of": 20 }))
    );

    // Deciding: what it reads as not lasting is skipped, and the writer is never given it.
    let http = client::fake()
        .with(MODEL, sure(0.04))
        .with(WRITER, writes(lesson("Unused")));
    let again = "no, that is wrong, we tag every release in git, i said so";
    session(&app, &mut machine, &token, &project, again).await;
    assert!(
        http.sent()
            .iter()
            .all(|request| request.url().contains("models.test"))
    );
    let made = list(&app, &token, "/api/decisions?kind=brain.keep").await;
    assert_eq!(
        (&made[0]["decider"], &made[0]["chosen"]),
        (&json!("model"), &json!("skip"))
    );
    assert_eq!(
        made[0]["candidates"][0]["rejected"],
        "It doesn't read as something that lasts"
    );
    assert!(suggestions(&app, &token, "waiting").await.is_empty());

    // Asked somewhere else it is another model: what it agreed on before isn't its record.
    assert_eq!(keep_kind(&app, &token).await["model"]["agreed"]["of"], 1);
    let mut moved = decider("Small one");
    moved["address"] = json!("https://models.test/v2/decisions");
    let changed = app.put(format!("/api/deciders/{id}")).token(&token);
    changed.json(moved).await.assert_ok();
    assert_eq!(
        keep_kind(&app, &token).await["model"]["agreed"],
        json!({ "right": 0, "of": 0 })
    );
}

#[laravel::test]
async fn a_model_that_fails_or_a_day_at_its_limit_leaves_the_rules_to_decide(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    let id = add(&app, &token, decider("Small one")).await;
    {
        let _http = client::fake().with(MODEL, reads_well);
        give(&app, &token, json!({ "decider": id, "live": true }))
            .await
            .assert_ok();
    }

    let http = client::fake()
        .with(MODEL, client::response().status(500))
        .with(WRITER, writes(lesson("Never deploy on a Friday")));
    session(&app, &mut machine, &token, &project, CORRECTION).await;
    let made = list(&app, &token, "/api/decisions?kind=brain.keep").await;
    assert_eq!(
        (&made[0]["decider"], &made[0]["chosen"]),
        (&json!("rules"), &json!("keep"))
    );
    assert_eq!(made[0].get("model"), None);
    assert_eq!(
        list(&app, &token, "/api/deciders").await[0]["failed"],
        "The model answered 500."
    );

    // At the day's limit it isn't asked at all.
    let limits = app
        .patch("/api/autonomy")
        .token(&token)
        .json(json!({ "daily": 0 }))
        .await;
    assert_eq!(limits.json()["daily"], 0);
    let asked = http.sent().len();
    let again = "no, that is wrong, we tag every release in git, i said so";
    session(&app, &mut machine, &token, &project, again).await;
    let to_model = |http: &client::HttpFake| {
        (http.sent().iter())
            .filter(|request| request.url().contains("models.test"))
            .count()
    };
    assert_eq!(to_model(&http), 1, "of {asked} requests");
    let made = list(&app, &token, "/api/decisions?kind=brain.keep").await;
    assert_eq!(made.len(), 2, "the rules decided about it alone");
    assert_eq!(
        (&made[0]["decider"], made[0].get("model")),
        (&json!("rules"), None)
    );
    // And it can't be tried either.
    give(&app, &token, json!({ "decider": id, "live": true }))
        .await
        .assert_status(422);
    assert_eq!(to_model(&http), 1);
}

#[laravel::test]
async fn another_model_starts_the_kinds_checks_over_and_takes_it_back_from_acting(
    app: Application,
) {
    let (token, _machine, _project) = ready(&app).await;
    for count in 0..59 {
        create!(Decision {
            id: format!("dec_00_keep_{count}"),
            kind: "brain.keep",
            subject: None::<String>,
            level: Level::Suggest,
            decider: "rules",
            rules: 1,
            facts: json!({}),
            candidates: Json(vec![]),
            chosen: Some("keep".to_owned()),
            pick: Some("keep".to_owned()),
            blocked: None::<String>,
            expected: None::<String>,
            agrees: None::<bool>,
            asked: Some(app::models::Ask::Suggest),
            open: false,
            correct: Some(true),
        })
        .await
        .unwrap();
    }
    give(&app, &token, json!({ "level": "act" }))
        .await
        .assert_ok();

    // A model only recorded changes nothing about how the kind decides.
    let id = add(&app, &token, decider("Small one")).await;
    let beside = give(&app, &token, json!({ "decider": id })).await.json();
    assert_eq!(
        (&beside["level"], &beside["evidence"]["checked"]),
        (&json!("act"), &json!(59))
    );

    // One that decides does: the checks so far were of the rules alone.
    let _http = client::fake().with(MODEL, reads_well);
    let live = give(&app, &token, json!({ "decider": id, "live": true }))
        .await
        .json();
    assert_eq!(
        (&live["level"], &live["back"]["why"]),
        (&json!("suggest"), &json!("Its model changed."))
    );
    assert_eq!(live["evidence"]["checked"], 0);
    give(&app, &token, json!({ "level": "act" }))
        .await
        .assert_unprocessable();

    // Asked as another model, it is another model: only recorded again, until it is tried.
    let mut newer = decider("Small one");
    newer["model"] = json!("small-decider-1.4");
    app.put(format!("/api/deciders/{id}"))
        .token(&token)
        .json(newer)
        .await
        .assert_ok();
    let model = keep_kind(&app, &token).await["model"].clone();
    assert_eq!((&model["live"], model.get("tried")), (&json!(false), None));

    // Out of the catalog, no kind has it.
    app.delete(format!("/api/deciders/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    assert_eq!(keep_kind(&app, &token).await["model"].get("decider"), None);
}
