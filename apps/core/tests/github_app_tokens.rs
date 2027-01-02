//! What a session's job gets to reach GitHub (story 3.5): the GitHub App's short-lived token when
//! it covers the session's repos, else the person's own, against a faked GitHub. The App's keys in
//! `support/` were made for these tests and are used nowhere else.
#![allow(clippy::unwrap_used)]

use ainkrad_protocol::link::Down;
use base64::Engine;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use laravel::http::client;
use laravel::testing::prelude::*;
use laravel::time::ToSpan;
use ring::signature::{RSA_PKCS1_2048_8192_SHA256, UnparsedPublicKey};
use serde_json::Value;

#[path = "support/github_app.rs"]
mod github_app;
#[path = "support/sessions.rs"]
mod sessions;
use github_app::*;
use sessions::{linked, linked_old, next, paired};

fn decoded(part: &str) -> Vec<u8> {
    URL_SAFE_NO_PAD.decode(part).unwrap()
}

#[laravel::test]
async fn without_an_app_a_start_carries_the_persons_token(app: Application) {
    let http = client::fake();
    let (token, mut machine) = ready(&app).await;
    let (id, github) = start(&app, &token, &mut machine, &["example/demo"]).await;
    let github = github.unwrap();
    assert_eq!(github.token, PERSON);
    assert_eq!(github.expires_at, None);
    http.assert_not_sent(|request| request.url().contains("installation"));
    assert!(given(&app, &token).await.is_empty());
    assert_eq!(access(&app, &token, &id).await, None);
}

#[laravel::test(app = with_app)]
async fn a_start_carries_the_apps_token_for_its_repos_only(app: Application) {
    let repos = ["example/demo", "Example/web"];
    let http = github(&["example/demo", "example/web"], made(FIRST, 3600));
    let (token, mut machine) = ready(&app).await;
    let (id, github) = start(&app, &token, &mut machine, &repos).await;
    let github = github.unwrap();
    assert_eq!(github.token, FIRST);
    assert!(
        github.owners.is_empty(),
        "no token of the person's beside it"
    );
    let now = u64::try_from(laravel::now().timestamp().as_second()).unwrap();
    let ends = github.expires_at.unwrap();
    assert!(ends > now + 3500 && ends <= now + 3600, "{ends}");
    // The agent's commits are still the person's.
    assert!(github.identity.is_some());

    // The person's own token, not the App's, is asked whether they can push.
    let checked = (http.sent().into_iter())
        .find(|request| request.url().ends_with("repos/example/web"))
        .unwrap();
    assert_eq!(
        checked.header("authorization").unwrap(),
        format!("Bearer {PERSON}")
    );
    let asked = (http.sent().into_iter())
        .find(|request| request.url().ends_with("/access_tokens"))
        .unwrap();
    assert_eq!(
        asked.data(),
        json!({
            "repositories": ["demo", "web"],
            "permissions": {
                "contents": "write", "pull_requests": "write", "issues": "read",
                "metadata": "read", "checks": "read", "statuses": "read", "actions": "read",
            },
        })
    );
    let jwt = asked.header("authorization").unwrap();
    let jwt = jwt.strip_prefix("Bearer ").unwrap();
    let (signed, signature) = jwt.rsplit_once('.').unwrap();
    let public: String = (PUBLIC.lines())
        .filter(|line| !line.starts_with("-----"))
        .collect();
    UnparsedPublicKey::new(
        &RSA_PKCS1_2048_8192_SHA256,
        STANDARD.decode(public).unwrap(),
    )
    .verify(signed.as_bytes(), &decoded(signature))
    .unwrap();
    let (header, claims) = signed.split_once('.').unwrap();
    let header: Value = serde_json::from_slice(&decoded(header)).unwrap();
    assert_eq!(header["alg"], "RS256");
    let claims: Value = serde_json::from_slice(&decoded(claims)).unwrap();
    assert_eq!(claims["iss"], "4242");
    let (iat, exp) = (
        claims["iat"].as_i64().unwrap(),
        claims["exp"].as_i64().unwrap(),
    );
    let now = laravel::now().timestamp().as_second();
    assert!(exp - iat < 600 && iat <= now - 50 && exp > now);

    assert_eq!(
        given(&app, &token).await,
        [json!({ "kind": "app", "repos": ["example/demo", "Example/web"] })]
    );
    assert_eq!(
        access(&app, &token, &id).await.as_deref(),
        Some("GitHub: a one-hour token for demo, web")
    );
}

#[laravel::test(app = with_pkcs8_key)]
async fn a_pkcs8_key_signs(app: Application) {
    let _http = github(&["example/demo"], made(FIRST, 3600));
    let (token, mut machine) = ready(&app).await;
    let (_, github) = start(&app, &token, &mut machine, &["example/demo"]).await;
    assert_eq!(github.unwrap().token, FIRST);
}

#[laravel::test(app = with_crlf_key)]
async fn a_key_with_windows_line_ends_signs(app: Application) {
    let _http = github(&["example/demo"], made(FIRST, 3600));
    let (token, mut machine) = ready(&app).await;
    let (_, github) = start(&app, &token, &mut machine, &["example/demo"]).await;
    assert_eq!(github.unwrap().token, FIRST);
}

#[laravel::test(app = with_open_key)]
async fn a_key_others_can_read_is_not_used(app: Application) {
    let http = client::fake();
    let (token, mut machine) = ready(&app).await;
    let (_, github) = start(&app, &token, &mut machine, &["example/demo"]).await;
    assert_eq!(github.unwrap().token, PERSON);
    http.assert_not_sent(|request| request.url().contains("installation"));
    assert_eq!(
        reasons(&app, &token).await,
        ["Others can read the GitHub App's private key; set its mode to 0600."]
    );
}

#[laravel::test(app = with_broken_key)]
async fn a_broken_key_is_said(app: Application) {
    let _http = client::fake();
    let (token, mut machine) = ready(&app).await;
    let (id, github) = start(&app, &token, &mut machine, &["example/demo"]).await;
    assert_eq!(github.unwrap().token, PERSON);
    assert_eq!(
        access(&app, &token, &id).await.as_deref(),
        Some("GitHub: your account. Core couldn't sign with the GitHub App's private key.")
    );
}

#[laravel::test(app = with_app)]
async fn a_machine_asking_again_gets_a_fresh_token_near_the_end_and_the_same_one_before(
    app: Application,
) {
    // The first is already within ten minutes of its end.
    let http = github(
        &["example/demo"],
        client::sequence()
            .push(made(FIRST, 300))
            .push(made(SECOND, 3600)),
    );
    let (token, mut machine) = ready(&app).await;
    let (id, github) = start(&app, &token, &mut machine, &["example/demo"]).await;
    assert_eq!(github.unwrap().token, FIRST);

    // Replaced, then reused: GitHub has no third answer to give.
    for _ in 0..2 {
        ask(&mut machine, &id).await;
        let Down::SessionGitHub { session_id, github } = next(&mut machine).await else {
            panic!("not a token")
        };
        assert_eq!(session_id.as_str(), id);
        assert_eq!(github.token, SECOND);
    }
    assert_eq!(asked_for_tokens(&http), 2);
    // One line per token made, none for the one reused.
    assert_eq!(given(&app, &token).await.len(), 2);

    // Another machine's ask for this session is ignored.
    let (other_token, _) = paired(&app, app::models::Kind::Runner).await;
    let mut other = linked(&app, &other_token).await;
    ask(&mut other, &id).await;
    assert_silent(&mut other).await;

    // So is one for a session that has ended.
    let mut session = app::models::Session::find(&id).await.unwrap().unwrap();
    laravel::model::update!(session {
        state: app::models::State::Ended
    })
    .await
    .unwrap();
    ask(&mut machine, &id).await;
    assert_silent(&mut machine).await;
}

#[laravel::test(app = with_app)]
async fn a_renewal_that_fails_sends_nothing_and_never_the_persons_token(app: Application) {
    let http = github(
        &["example/demo"],
        client::sequence().push(made(FIRST, 300)).push(500),
    );
    let (token, mut machine) = ready(&app).await;
    let (id, _) = start(&app, &token, &mut machine, &["example/demo"]).await;
    // The second ask within a minute isn't put to GitHub again.
    for _ in 0..2 {
        ask(&mut machine, &id).await;
        assert_silent(&mut machine).await;
    }
    assert_eq!(asked_for_tokens(&http), 2);
    assert_eq!(
        access(&app, &token, &id).await.as_deref(),
        Some(
            "GitHub: the one-hour token couldn't be renewed. \
             GitHub didn't answer when Core asked it for the App's token."
        )
    );
    assert_eq!(given(&app, &token).await.len(), 2);
}

#[laravel::test(app = with_app)]
async fn a_person_who_cannot_push_keeps_their_own_token(app: Application) {
    let http = client::fake()
        .with("repos/example/gone", 404)
        .with("repos/example/locked", 403)
        .with(
            "repos/example/demo",
            json!({ "permissions": { "push": false } }),
        );
    let (token, mut machine) = ready(&app).await;
    for repo in ["example/gone", "example/demo", "example/locked"] {
        let (_, github) = start(&app, &token, &mut machine, &[repo]).await;
        assert_eq!(github.unwrap().token, PERSON);
    }
    http.assert_not_sent(|request| request.url().contains("installation"));
    assert_eq!(
        reasons(&app, &token).await,
        [
            "Your GitHub account can't open example/gone.",
            "Your GitHub account can't push to example/demo.",
            "GitHub refused the check of your access to example/locked.",
        ]
    );
}

#[laravel::test(app = with_app)]
async fn whenever_the_app_gives_no_token_the_persons_goes_and_the_log_says_why(app: Application) {
    let _http = client::fake()
        .with(
            "repos/example/demo/installation",
            client::sequence().push(404).push(401).push(500),
        )
        .with(
            "repos/example/demo",
            json!({ "permissions": { "push": true } }),
        );
    let (token, mut machine) = ready(&app).await;
    for _ in 0..3 {
        let (_, github) = start(&app, &token, &mut machine, &["example/demo"]).await;
        let github = github.unwrap();
        assert_eq!(github.token, PERSON);
        assert_eq!(github.expires_at, None);
        // A failure answers for a minute.
        app.travel(2.minutes());
    }
    assert_eq!(
        reasons(&app, &token).await,
        [
            "The GitHub App isn't installed on example/demo.",
            "GitHub refused the App's id or private key.",
            "GitHub didn't answer when Core asked it for the App's token.",
        ]
    );
}

#[laravel::test(app = with_app)]
async fn repos_of_two_owners_get_a_token_each(app: Application) {
    let _http = client::fake()
        .with("repos/example/demo/installation", json!({ "id": 77 }))
        .with("repos/elsewhere/web/installation", json!({ "id": 88 }))
        .with("app/installations/77/access_tokens", made(FIRST, 3600))
        .with("app/installations/88/access_tokens", made(SECOND, 1800))
        .with("repos/*", json!({ "permissions": { "push": true } }));
    let (token, mut machine) = ready(&app).await;
    let repos = ["example/demo", "elsewhere/web"];
    let (_, github) = start(&app, &token, &mut machine, &repos).await;
    let github = github.unwrap();
    assert_eq!(github.token, FIRST);
    assert_eq!(github.owners["example"], FIRST);
    assert_eq!(github.owners["elsewhere"], SECOND);
    let now = u64::try_from(laravel::now().timestamp().as_second()).unwrap();
    assert!(github.expires_at.unwrap() <= now + 1800, "the first to end");
}

#[laravel::test(app = with_app)]
async fn an_old_machine_gets_the_persons_token(app: Application) {
    let http = client::fake();
    let (token, runner_token) = connected(&app).await;
    let mut machine = linked_old(&app, &runner_token).await;
    let (id, github) = start(&app, &token, &mut machine, &["example/demo"]).await;
    let github = github.unwrap();
    assert_eq!((github.token.as_str(), github.expires_at), (PERSON, None));
    http.assert_not_sent(|request| request.url().contains("installation"));
    let line = access(&app, &token, &id).await.unwrap();
    assert!(line.ends_with("update it."), "{line}");
}

#[laravel::test(app = with_app)]
async fn a_session_with_no_github_repo_gets_no_token(app: Application) {
    let _http = client::fake();
    let (token, mut machine) = ready(&app).await;
    let (id, github) = start(&app, &token, &mut machine, &[]).await;
    // No token, and the commits are still the person's.
    let github = github.unwrap();
    assert!(github.token.is_empty() && github.owners.is_empty());
    assert_eq!(github.expires_at, None);
    assert!(github.identity.is_some());
    assert_eq!(
        access(&app, &token, &id).await.as_deref(),
        Some("GitHub: none, because this AI Session has no GitHub repo.")
    );
    assert_eq!(given(&app, &token).await, [json!({ "kind": "none" })]);
}

#[laravel::test(app = with_app)]
async fn a_start_owed_is_sent_after_the_welcome(app: Application) {
    let _http = github(&["example/demo"], made(FIRST, 3600));
    let (token, runner_token) = connected(&app).await;
    let mut machine = linked(&app, &runner_token).await;
    start(&app, &token, &mut machine, &["example/demo"]).await;
    drop(machine);
    // `linked` reads the welcome first; the start, built off the link's loop, follows it.
    let mut again = linked(&app, &runner_token).await;
    let Down::SessionStart(owed) = next(&mut again).await else {
        panic!("not a start")
    };
    assert_eq!(owed.github.unwrap().token, FIRST);
}

#[laravel::test(app = with_app)]
async fn a_session_ended_while_its_start_was_built_gets_none(app: Application) {
    let _http = github(&["example/demo"], made(FIRST, 3600));
    let (token, mut machine) = ready(&app).await;
    let (id, _) = start(&app, &token, &mut machine, &["example/demo"]).await;
    // The session as the start was built from it.
    let before = app::models::Session::find(&id).await.unwrap().unwrap();
    let hub = laravel::resolve::<app::hub::Hub>().await.unwrap();
    app::sessions::start(&hub, &before).await.unwrap();
    assert!(matches!(next(&mut machine).await, Down::SessionStart(_)));

    let mut session = app::models::Session::find(&id).await.unwrap().unwrap();
    laravel::model::update!(session {
        state: app::models::State::Ended
    })
    .await
    .unwrap();
    app::sessions::start(&hub, &before).await.unwrap();
    assert_silent(&mut machine).await;
}

#[laravel::test(app = with_app)]
async fn a_push_asks_only_the_account_of_the_pushed_repos_owner(app: Application) {
    const OTHER: &str = "gho_made_up_other_account_token_0123";
    let http = client::fake()
        .with("repos/example/demo/installation", json!({ "id": 77 }))
        .with("repos/elsewhere/web/installation", json!({ "id": 88 }))
        .with("app/installations/77/access_tokens", made(FIRST, 3600))
        .with("app/installations/88/access_tokens", made(SECOND, 3600))
        .with("repos/*", json!({ "permissions": { "push": true } }));
    let (token, mut machine) = ready(&app).await;
    let (_, device) = paired(&app, app::models::Kind::App).await;
    connect(OTHER, "elsewhere", &device).await;
    let repos = ["example/demo", "elsewhere/web"];
    let (id, _) = start(&app, &token, &mut machine, &repos).await;
    let session = app::models::Session::find(&id).await.unwrap().unwrap();
    // Past the start's cached tokens, so the push asks GitHub afresh.
    app.travel(2.hours());
    let before = http.sent().len();

    let github = app::github::for_push(&session, &["elsewhere".to_owned()])
        .await
        .unwrap()
        .unwrap();
    assert_eq!(github.token, SECOND);
    assert!(github.owners.is_empty());
    let asked = http.sent().split_off(before);
    assert!(!asked.is_empty());
    assert!(
        asked
            .iter()
            .all(|request| !request.url().contains("example/demo")),
        "the other owner's repo is not asked about"
    );
}

#[laravel::test(app = with_app)]
async fn a_renewal_says_when_the_persons_account_is_gone(app: Application) {
    let _http = github(&["example/demo"], made(FIRST, 300));
    let (token, mut machine) = ready(&app).await;
    let (id, _) = start(&app, &token, &mut machine, &["example/demo"]).await;
    let mut login = app::models::Login::find("lgn_example")
        .await
        .unwrap()
        .unwrap();
    laravel::model::update!(login {
        state: app::models::AccountState::Expired
    })
    .await
    .unwrap();
    ask(&mut machine, &id).await;
    assert_silent(&mut machine).await;
    assert_eq!(
        access(&app, &token, &id).await.as_deref(),
        Some(
            "GitHub: the one-hour token couldn't be renewed. \
             No GitHub account is connected and ready."
        )
    );
}

#[laravel::test(app = with_app)]
async fn a_token_made_for_one_account_is_not_handed_to_the_next(app: Application) {
    const OTHER: &str = "gho_made_up_other_account_token_0123";
    let _http = client::fake()
        .with("repos/example/demo/installation", json!({ "id": 77 }))
        .with("app/installations/77/access_tokens", made(FIRST, 3600))
        .with(
            "repos/example/demo",
            client::sequence()
                .push(client::response().json(json!({ "permissions": { "push": true } })))
                .push(client::response().json(json!({ "permissions": { "push": false } }))),
        );
    let (token, mut machine) = ready(&app).await;
    let (_, github) = start(&app, &token, &mut machine, &["example/demo"]).await;
    assert_eq!(github.unwrap().token, FIRST);

    let (_, device) = paired(&app, app::models::Kind::App).await;
    (app::models::Login::find("lgn_example")
        .await
        .unwrap()
        .unwrap())
    .delete()
    .await
    .unwrap();
    connect(OTHER, "elsewhere", &device).await;
    let (_, github) = start(&app, &token, &mut machine, &["example/demo"]).await;
    assert_eq!(github.unwrap().token, OTHER);
    assert_eq!(
        reasons(&app, &token).await,
        ["Your GitHub account can't push to example/demo."]
    );
}

#[laravel::test(app = with_app)]
async fn a_token_github_refuses_marks_its_account_expired(app: Application) {
    let _http = client::fake().with("repos/example/demo", 401);
    let (token, mut machine) = ready(&app).await;
    start(&app, &token, &mut machine, &["example/demo"]).await;
    let login = app::models::Login::find("lgn_example")
        .await
        .unwrap()
        .unwrap();
    assert_eq!(login.state, app::models::AccountState::Expired);
}
