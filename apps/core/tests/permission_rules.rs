//! The kinds of command the person always allows in a project: a request for one plain command
//! of that kind, inside the session's folder, is answered by their rule; a bundle, a command
//! given another folder, another project and a removed rule all still ask.
#![allow(clippy::unwrap_used)]

#[path = "support/sessions.rs"]
mod sessions;
#[path = "support/suggestions.rs"]
mod suggestions;

use ainkrad_protocol::link::Down;
use app::models::Kind;
use laravel::testing::prelude::*;
use serde_json::Value;
use sessions::{Socket, linked, next, paired, said, start};
use suggestions::{list, until};

const KEPT: &str = "gh run rerun --failed";

/// A request to run `command`, as a session row; `inside`: its machine says it runs in the
/// session's folder.
fn command(id: &str, command: &str, inside: bool) -> Value {
    let call = json!({ "toolCallId": id, "title": command, "kind": "execute", "rawInput": { "command": command } });
    json!({ "kind": "ask", "data": { "ask_id": id, "tool_call": call, "runs_inside": inside,
        // A machine can't say what may always be allowed: Core does.
        "always": "rm",
        "options": [{ "option_id": "yes", "name": "Allow", "kind": "allow_once" },
                    { "option_id": "no", "name": "Reject", "kind": "reject_once" }] } })
}

/// The answer Core sends the machine next: the request, the option, and the rule that gave it.
async fn answer_sent(machine: &mut Socket) -> (String, String, Option<String>) {
    let sent = next(machine).await;
    let Down::SessionAnswer {
        ask_id,
        option_id,
        rule,
        ..
    } = sent
    else {
        panic!("expected an answer, got {sent:?}");
    };
    (ask_id, option_id, rule)
}

/// The request stays open until the person refuses it: Core has looked at it (`decisions` are
/// recorded by then) and sent nothing.
async fn waits(
    app: &Application,
    token: &str,
    machine: &mut Socket,
    (session, ask): (&str, &str),
    decisions: usize,
) -> Value {
    until("the request is looked at", async || {
        list(app, token, "/api/decisions?kind=ask.permission")
            .await
            .len()
            == decisions
    })
    .await;
    let shown = app.get(format!("/api/sessions/{session}")).token(token);
    let open = shown.await.json()["pending_ask"].clone();
    assert_eq!(open["ask_id"], ask, "it still waits for the person");
    let answer = json!({ "ask_id": ask, "option_id": "no" });
    let sent = app.post(format!("/api/sessions/{session}/answer"));
    sent.token(token).json(answer).await.assert_status(202);
    assert_eq!(
        answer_sent(machine).await,
        (ask.to_owned(), "no".to_owned(), None),
        "nothing was answered before the person did"
    );
    open
}

async fn rules(app: &Application, token: &str) -> Vec<Value> {
    list(app, token, "/api/permission-rules").await
}

#[laravel::test]
async fn a_kind_the_person_always_allows_is_answered_by_their_rule_and_nothing_else_is(
    app: Application,
) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let session = start(&app, &mut machine, &token, json!({})).await;
    let keep = |body: Value| app.post("/api/permission-rules").token(&token).json(body);

    // A bundle has no kind to keep, and neither has a command given another folder.
    let bundle = command("c1", "gh run rerun 41 --failed; rm -rf build", true);
    said(&mut machine, &session, 1, &[bundle]).await;
    let asked = json!({ "session_id": session, "ask_id": "c1" });
    keep(asked).await.assert_status(422);
    let open = waits(&app, &token, &mut machine, (&session, "c1"), 1).await;
    assert_eq!(open.get("always"), None);
    let elsewhere = command("c2", "gh run rerun 41 --failed", false);
    said(&mut machine, &session, 2, &[elsewhere]).await;
    let open = waits(&app, &token, &mut machine, (&session, "c2"), 2).await;
    assert_eq!(open.get("always"), None);

    // One plain command inside the folder says what "always" covers. Keeping it allows this
    // one, as the person's own answer.
    let plain = command("c3", "gh run rerun 41 --failed", true);
    said(&mut machine, &session, 3, &[plain]).await;
    until("the request is open", async || {
        let shown = app.get(format!("/api/sessions/{session}")).token(&token);
        shown.await.json()["pending_ask"]["always"] == KEPT
    })
    .await;
    let kept = keep(json!({ "session_id": session, "ask_id": "c3" })).await;
    kept.assert_created();
    let rule = kept.json();
    assert_eq!((&rule["kind"], &rule["used"]), (&json!(KEPT), &json!(0)));
    assert_eq!(rule["session_id"], session);
    assert_eq!(
        answer_sent(&mut machine).await,
        ("c3".to_owned(), "yes".to_owned(), None)
    );

    // The next one of that kind is answered by the rule, which says so on the answer.
    let again = command("c4", "gh run rerun 57 --failed", true);
    said(&mut machine, &session, 4, &[again]).await;
    assert_eq!(
        answer_sent(&mut machine).await,
        ("c4".to_owned(), "yes".to_owned(), Some(KEPT.to_owned()))
    );
    until("the rule counts it", async || {
        rules(&app, &token).await[0]["used"] == 1
    })
    .await;

    // Another kind asks, and so does the same kind as part of a bundle, or in another project.
    let other = command("c5", "gh run cancel 57", true);
    said(&mut machine, &session, 5, &[other]).await;
    waits(&app, &token, &mut machine, (&session, "c5"), 4).await;
    let bundle = command(
        "c6",
        "gh run rerun 57 --failed && git push origin main",
        true,
    );
    said(&mut machine, &session, 6, &[bundle]).await;
    waits(&app, &token, &mut machine, (&session, "c6"), 5).await;
    let stranger = start(&app, &mut machine, &token, json!({})).await;
    let same = command("d1", "gh run rerun 57 --failed", true);
    said(&mut machine, &stranger, 1, &[same]).await;
    waits(&app, &token, &mut machine, (&stranger, "d1"), 6).await;

    // Removed, it asks again; put back, it answers again. Only one plain command can be put back.
    let id = rule["id"].as_str().unwrap();
    let removed = app.delete(format!("/api/permission-rules/{id}"));
    removed.token(&token).await.assert_status(204);
    assert!(rules(&app, &token).await.is_empty());
    let after = command("c7", "gh run rerun 58 --failed", true);
    said(&mut machine, &session, 7, &[after]).await;
    waits(&app, &token, &mut machine, (&session, "c7"), 7).await;
    let project = rule["project_id"].as_str().unwrap();
    for not_a_kind in [
        "rm -rf build",
        "gh run rerun 'x y'",
        "gh run rerun; rm -rf .",
    ] {
        let back = json!({ "project_id": project, "kind": not_a_kind });
        keep(back).await.assert_status(422);
    }
    keep(json!({ "project_id": project }))
        .await
        .assert_status(422);
    let back = json!({ "project_id": project, "kind": KEPT });
    keep(back).await.assert_created();
    let back = command("c8", "gh run rerun 59 --failed", true);
    said(&mut machine, &session, 8, &[back]).await;
    assert_eq!(
        answer_sent(&mut machine).await,
        ("c8".to_owned(), "yes".to_owned(), Some(KEPT.to_owned()))
    );
}

#[laravel::test]
async fn a_rule_answers_nothing_once_a_sessions_answers_are_stopped(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let session = start(&app, &mut machine, &token, json!({})).await;
    let shown = app.get(format!("/api/sessions/{session}")).token(&token);
    let project = shown.await.json()["project_id"].clone();
    let rule = json!({ "project_id": project, "kind": KEPT });
    let kept = app.post("/api/permission-rules").token(&token).json(rule);
    kept.await.assert_created();

    laravel::db::table("sessions")
        .filter(laravel::db::col("id").eq(&session))
        .update(laravel::db::values! { "answers_stopped": "outside" })
        .await
        .unwrap();
    let plain = command("c1", "gh run rerun 41 --failed", true);
    said(&mut machine, &session, 1, &[plain]).await;
    waits(&app, &token, &mut machine, (&session, "c1"), 1).await;

    // Refusals stop what Ainkrad answers, not the person's own rule.
    laravel::db::table("sessions")
        .filter(laravel::db::col("id").eq(&session))
        .update(laravel::db::values! { "answers_stopped": "refused" })
        .await
        .unwrap();
    let again = command("c2", "gh run rerun 42 --failed", true);
    said(&mut machine, &session, 2, &[again]).await;
    assert_eq!(
        answer_sent(&mut machine).await,
        ("c2".to_owned(), "yes".to_owned(), Some(KEPT.to_owned()))
    );

    // Text from outside outranks the refusals: the rule stops with it.
    app::decisions::permission::took_in(&session).await.unwrap();
    let third = command("c3", "gh run rerun 43 --failed", true);
    said(&mut machine, &session, 3, &[third]).await;
    waits(&app, &token, &mut machine, (&session, "c3"), 2).await;
}

#[laravel::test]
async fn a_deleted_projects_rules_answer_nothing_and_are_not_listed_or_put_back(app: Application) {
    let (token, _) = paired(&app, Kind::App).await;
    let (runner_token, _) = paired(&app, Kind::Runner).await;
    let mut machine = linked(&app, &runner_token).await;
    let session = start(&app, &mut machine, &token, json!({})).await;
    let shown = app.get(format!("/api/sessions/{session}")).token(&token);
    let project = shown.await.json()["project_id"].clone();
    let rule = json!({ "project_id": project, "kind": KEPT });
    let keep = || {
        let kept = app.post("/api/permission-rules").token(&token);
        kept.json(rule.clone())
    };
    keep().await.assert_created();

    laravel::db::table("projects")
        .filter(laravel::db::col("id").eq(project.as_str().unwrap()))
        .update(laravel::db::values! { "deleted_at": laravel::now().timestamp() })
        .await
        .unwrap();
    assert!(rules(&app, &token).await.is_empty());
    keep().await.assert_status(404);
    let plain = command("c1", "gh run rerun 41 --failed", true);
    said(&mut machine, &session, 1, &[plain]).await;
    waits(&app, &token, &mut machine, (&session, "c1"), 1).await;
}
