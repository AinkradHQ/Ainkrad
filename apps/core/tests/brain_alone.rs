//! The Brain working without the person (B5): the memories that bear on a prompt are told with
//! it, a proposed memory no prompt needed is archived, and once "Which lessons the Brain keeps"
//! may act, what is the person's words alone is saved at once, with a spot check that can take
//! it back. The model is the tests' stand-in (`BRAIN_MODEL=words`), the writer a fake.
#![allow(clippy::unwrap_used)]

use laravel::db;
use laravel::http::client;
use laravel::lottery::Lottery;
use laravel::testing::prelude::*;
use serde_json::Value;

#[path = "support/sessions.rs"]
mod sessions;
#[path = "support/suggestions.rs"]
mod suggestions;
use sessions::{chunk, said, start, turn_end, typed};
use suggestions::{
    WRITER, acting, answer, lesson, list, prompted, ready, suggestions, until, writes,
};

const LINT: &str = "Run the linter before every commit.";
const PRS: &str = "Target the development branch with every pull request.";

async fn remember(app: &Application, token: &str, body: Value) -> String {
    let saved = (app.post("/api/brain/memories").token(token).json(body)).await;
    saved.assert_created();
    saved.json()["memory"]["id"].as_str().unwrap().to_owned()
}

/// A session of `project` whose first turn is over, so it takes a prompt; the agent said `reply`.
async fn waiting(
    app: &Application,
    machine: &mut sessions::Socket,
    token: &str,
    project: &str,
    reply: &str,
) -> String {
    let id = start(app, machine, token, json!({ "project_id": project })).await;
    let rows = [typed("Fix login"), chunk(reply), turn_end()];
    said(machine, &id, 1, &rows).await;
    id
}

/// What the writer was given in its `call`th call.
fn given(http: &client::HttpFake, call: usize) -> String {
    let asked = http.sent()[call].data();
    asked["messages"][1]["content"].as_str().unwrap().to_owned()
}

/// The memories once there are `count`: a turn is looked at just after its rows are acked.
async fn memories(app: &Application, token: &str, count: usize) -> Vec<Value> {
    until("that many memories", async || {
        list(app, token, "/api/brain/memories").await.len() == count
    })
    .await;
    list(app, token, "/api/brain/memories").await
}

/// The newest decision about a lesson.
async fn decision(app: &Application, token: &str) -> Value {
    list(app, token, "/api/decisions?kind=brain.keep").await[0].clone()
}

#[laravel::test]
async fn a_memory_that_bears_on_a_prompt_is_told_with_it_once(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    remember(&app, &token, json!({ "body": LINT, "project_id": project })).await;
    let prs = json!({ "body": PRS, "why": "main holds releases.", "project_id": project });
    remember(&app, &token, prs).await;
    let picks = client::sequence()
        .push(writes(json!([1])))
        .push(writes(json!([])));
    let http = client::fake().with(WRITER, picks);
    let id = waiting(&app, &mut machine, &token, &project, "Done.").await;

    // The writer picks from the project's memories, and the agent hears its pick before the prompt.
    let ask = json!({ "text": "open a pull request for this change now" });
    let told = prompted(&app, &mut machine, &token, &id, 4, ask.clone()).await;
    let told = told.unwrap();
    let asked = given(&http, 0);
    assert!(asked.contains("PROMPT:\nopen a pull request for this change now"));
    let (first, other) = match asked.contains(&format!("1. {LINT}")) {
        true => (LINT, PRS),
        false => (PRS, LINT),
    };
    assert!(told.contains(first) && !told.contains(other));
    // That is a use of it.
    for memory in list(&app, &token, "/api/brain/memories").await {
        assert_eq!(memory["matched"], u64::from(memory["body"] == first));
    }

    // Once a session: the next prompt is offered the other one only, and none bears on it.
    let told = prompted(&app, &mut machine, &token, &id, 6, ask).await;
    assert_eq!(told, None);
    let asked = given(&http, 1);
    assert!(asked.contains(other) && !asked.contains(first));

    // A prompt of a few words asks for nothing a memory could bear on.
    let few = json!({ "text": "yes go ahead" });
    assert_eq!(
        prompted(&app, &mut machine, &token, &id, 8, few).await,
        None
    );
    http.assert_sent_count(2);
}

#[laravel::test]
async fn a_proposed_memory_no_prompt_needed_is_archived_until_the_person_stands_by_it(
    app: Application,
) {
    let (token, mut machine, project) = ready(&app).await;
    let fact =
        json!({ "body": "Postgres holds the queue.", "kind": "fact", "project_id": project });
    let proposed = remember(&app, &token, fact).await;
    let own = remember(&app, &token, json!({ "body": LINT, "project_id": project })).await;
    db::query!("UPDATE memories SET via = 'suggested' WHERE id = {proposed}")
        .update()
        .await
        .unwrap();
    let _http = client::fake().with(WRITER, writes(json!([])));
    let id = waiting(&app, &mut machine, &token, &project, "Done.").await;
    // 29 sessions before this one were offered both, and no prompt of theirs needed either.
    db::query!(
        "INSERT INTO sessions SELECT (jsonb_populate_record(s, jsonb_build_object('id', 'ses_00_' || n))).*
         FROM sessions s, generate_series(1, 29) n WHERE s.id = {id}"
    )
    .insert()
    .await
    .unwrap();
    db::query!(
        "INSERT INTO brain_matches (session_id, memory_id)
         SELECT 'ses_00_' || n, m.id FROM generate_series(1, 29) n, memories m"
    )
    .insert()
    .await
    .unwrap();

    let ask = json!({ "text": "why is the build so slow today" });
    assert_eq!(
        prompted(&app, &mut machine, &token, &id, 4, ask).await,
        None
    );
    // The thirtieth archives the one the Brain proposed. What the person saved never fades.
    let archived = async |id: &str| {
        let all = list(&app, &token, "/api/brain/memories").await;
        let memory = all.iter().find(|memory| memory["id"] == id).unwrap();
        memory.get("archived_at").is_some()
    };
    assert!(archived(&proposed).await && !archived(&own).await);
    let brief = async || {
        let path = format!("/api/brain/brief?project={project}");
        let brief = app.get(path).token(&token).await.json();
        brief["text"].as_str().unwrap().to_owned()
    };
    assert!(brief().await.contains(LINT) && !brief().await.contains("Postgres"));

    // Standing by it brings it back.
    let confirm = app.post(format!("/api/brain/memories/{proposed}/confirm"));
    confirm.token(&token).await.assert_ok();
    assert!(!archived(&proposed).await);
    assert!(brief().await.contains("Postgres holds the queue."));
}

#[laravel::test]
async fn an_acting_kind_saves_only_what_is_the_persons_words_alone(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    acting(&app, &token).await;
    Lottery::always_lose();
    let answers = client::sequence()
        .push(writes(lesson("Run the linter before every commit")))
        // From here a memory is kept, so each prompt is picked for first.
        .push(writes(json!([])))
        .push(writes(lesson("Never push straight to the main branch")))
        .push(writes(json!([])))
        .push(writes(lesson("Never skip the linter")));
    let http = client::fake().with(WRITER, answers);
    let reply = "I will also delete the old backups every night.";
    let id = waiting(&app, &mut machine, &token, &project, reply).await;

    // Typed in an app, which marks what is pasted: saved at once, and nobody is asked.
    let own =
        json!({ "text": "from now on always run the linter before every commit", "pasted": [] });
    prompted(&app, &mut machine, &token, &id, 4, own).await;
    let saved = memories(&app, &token, 1).await;
    assert_eq!(saved[0]["body"], LINT);
    assert_eq!(saved[0]["via"], "suggested");
    assert_eq!(saved[0]["source"]["seq"], 4);
    let made = decision(&app, &token).await;
    assert_eq!(
        (&made["level"], &made["chosen"], &made["open"]),
        (&json!("act"), &json!("keep"), &json!(false))
    );
    assert!(made.get("asked").is_none());
    assert_eq!(suggestions(&app, &token, "kept").await.len(), 1);
    // The writer wasn't given the agent's message: nothing of the agent's can be in the sentence.
    assert!(
        given(&http, 0).contains("always run the linter") && !given(&http, 0).contains("backups")
    );

    // From a sender that marks nothing, pasted words may be among the typed: the person is asked.
    let unmarked = json!({ "text": "from now on never push straight to the main branch" });
    prompted(&app, &mut machine, &token, &id, 6, unmarked).await;
    until("the lesson waits", async || {
        suggestions(&app, &token, "waiting").await.len() == 1
    })
    .await;
    let made = decision(&app, &token).await;
    assert_eq!(
        (&made["level"], &made["asked"], &made["open"]),
        (&json!("suggest"), &json!("suggest"), &json!(true))
    );

    // An answer to the agent needs the agent's message to be understood: the person is asked.
    let correction = json!({ "text": "no, always run the linter before every commit and never skip it", "pasted": [] });
    prompted(&app, &mut machine, &token, &id, 8, correction).await;
    until("the correction waits", async || {
        suggestions(&app, &token, "waiting").await.len() == 2
    })
    .await;
    assert!(given(&http, 4).contains("backups"));
    assert_eq!(memories(&app, &token, 1).await.len(), 1);
}

#[laravel::test]
async fn a_spot_check_that_says_no_takes_the_save_back(app: Application) {
    let (token, mut machine, project) = ready(&app).await;
    acting(&app, &token).await;
    // Every save is spot-checked.
    Lottery::always_win();
    let wording = writes(lesson("Run the linter before every commit"));
    let _http = client::fake().with(WRITER, wording);
    let id = waiting(&app, &mut machine, &token, &project, "Done.").await;
    let own =
        json!({ "text": "from now on always run the linter before every commit", "pasted": [] });
    prompted(&app, &mut machine, &token, &id, 4, own).await;

    // Saved already, and put to the person after the fact.
    assert_eq!(memories(&app, &token, 1).await[0]["body"], LINT);
    let spot = decision(&app, &token).await;
    assert_eq!(
        (&spot["level"], &spot["asked"], &spot["open"]),
        (&json!("act"), &json!("spot"), &json!(true))
    );

    // No: the memory is gone, the lesson counts as skipped, and the kind asks again.
    let answered = answer(&app, &token, &spot, "skip").await;
    assert_eq!(answered["right"], false);
    assert!(memories(&app, &token, 0).await.is_empty());
    assert_eq!(suggestions(&app, &token, "skipped").await.len(), 1);
    let kinds = list(&app, &token, "/api/decision-kinds").await;
    let keep = kinds
        .iter()
        .find(|kind| kind["id"] == "brain.keep")
        .unwrap();
    assert_eq!(keep["level"], "suggest");
}
