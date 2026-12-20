//! Lore folders, Trash, templates and the today note.
#![allow(clippy::unwrap_used)]

use laravel::testing::prelude::*;

#[path = "support/lore.rs"]
mod lore;
#[path = "support/terminals.rs"]
mod terminals;
use lore::{new_note, save, template_ids, token};

#[laravel::test]
async fn trash_restore_and_forever(app: Application) {
    let token = token(&app).await;
    let folder = app
        .post("/api/lore/folders")
        .token(&token)
        .json(json!({ "name": "Ideas" }))
        .await;
    folder.assert_created();
    let folder = folder.json();
    let note = new_note(
        &app,
        &token,
        json!({ "title": "Garden", "folder_id": folder["id"] }),
    )
    .await;
    // Moving out of a folder and back makes no version. "" is no folder too: generated clients
    // drop a null.
    for none in [json!(null), json!("")] {
        let out = save(&app, &token, &note["id"], json!({ "folder_id": none })).await;
        out.assert_ok().assert_json(json!({ "version": 1 }));
        assert!(
            out.json().get("folder_id").is_none(),
            "{none}: {}",
            out.json()
        );
        save(
            &app,
            &token,
            &note["id"],
            json!({ "folder_id": folder["id"] }),
        )
        .await
        .assert_ok()
        .assert_json(json!({ "folder_id": folder["id"], "version": 1 }));
    }
    save(
        &app,
        &token,
        &note["id"],
        json!({ "folder_id": "nfd_gone" }),
    )
    .await
    .assert_unprocessable();
    let id = note["id"].as_str().unwrap();
    app.delete(format!("/api/lore/notes/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    let trash = app
        .get("/api/lore/notes?trashed=true")
        .token(&token)
        .await
        .json();
    assert_eq!(trash[0]["id"], note["id"]);
    assert!(trash[0]["deleted_at"].is_string());
    save(&app, &token, &note["id"], json!({ "pinned": true }))
        .await
        .assert_status(409);
    app.post(format!("/api/lore/notes/{id}/restore"))
        .token(&token)
        .await
        .assert_ok();

    // Deleting the folder trashes its note; its Undo brings both back.
    let fid = folder["id"].as_str().unwrap();
    app.delete(format!("/api/lore/folders/{fid}"))
        .token(&token)
        .await
        .assert_no_content();
    let folders = app.get("/api/lore/folders").token(&token).await.json();
    assert!(
        folders
            .as_array()
            .unwrap()
            .iter()
            .all(|f| f["id"] != folder["id"])
    );
    let back = app
        .post(format!("/api/lore/folders/{fid}/restore"))
        .token(&token)
        .await;
    back.assert_ok()
        .assert_json(json!({ "name": "Ideas", "note_count": 1 }));

    app.delete(format!("/api/lore/trash/{id}"))
        .token(&token)
        .await
        .assert_status(409);
    app.delete(format!("/api/lore/notes/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    app.delete(format!("/api/lore/trash/{id}"))
        .token(&token)
        .await
        .assert_no_content();
    app.get(format!("/api/lore/notes/{id}"))
        .token(&token)
        .await
        .assert_not_found();
    let other = new_note(&app, &token, json!({ "title": "Old" })).await;
    let oid = other["id"].as_str().unwrap();
    app.delete(format!("/api/lore/notes/{oid}"))
        .token(&token)
        .await
        .assert_no_content();
    let emptied = app.delete("/api/lore/trash").token(&token).await;
    emptied.assert_ok().assert_json(json!({ "deleted": 1 }));
    // Daily and Templates stay.
    let daily = (folders.as_array().unwrap().iter())
        .find(|f| f["kind"] == "daily")
        .unwrap();
    let did = daily["id"].as_str().unwrap();
    app.delete(format!("/api/lore/folders/{did}"))
        .token(&token)
        .await
        .assert_status(409);
    app.post("/api/lore/folders")
        .token(&token)
        .json(json!({ "name": "ideas" }))
        .await
        .assert_unprocessable();
}

#[laravel::test]
async fn templates_are_seeded_and_today_is_made_once(app: Application) {
    let token = token(&app).await;
    let folders = app.get("/api/lore/folders").token(&token).await.json();
    let templates = (folders.as_array().unwrap().iter())
        .find(|f| f["kind"] == "templates")
        .unwrap();
    assert_eq!(templates["note_count"], 3);
    let today = app
        .get("/api/lore/today?date=2026-12-19")
        .token(&token)
        .await;
    today
        .assert_ok()
        .assert_json(json!({ "title": "Saturday 19 December", "day": "2026-12-19" }));
    let today = today.json();
    assert!(
        today["body"]
            .as_str()
            .unwrap()
            .starts_with("# Saturday 19 December\n## Plan")
    );
    let again = app
        .get("/api/lore/today?date=2026-12-19")
        .token(&token)
        .await
        .json();
    assert_eq!(again["id"], today["id"]);
    // A bad date is one 422 at `date`, malformed or impossible, here and on note create.
    for bad in ["2026-02-30", "19-12-2026", "2026-12-19T00:00"] {
        let answer = app
            .get(format!("/api/lore/today?date={bad}"))
            .token(&token)
            .await;
        answer.assert_unprocessable();
        assert_eq!(
            answer.json()["error"]["fields"]["date"][0],
            "Give the date as YYYY-MM-DD, a day on the calendar."
        );
    }

    let tid = templates["id"].as_str().unwrap();
    let meeting = app
        .get(format!("/api/lore/notes?folder={tid}&sort=title"))
        .token(&token)
        .await
        .json();
    let meeting = (meeting.as_array().unwrap().iter())
        .find(|n| n["title"] == "Meeting")
        .unwrap();
    let made = new_note(
        &app,
        &token,
        json!({ "title": "Harbor sync", "template_id": meeting["id"] }),
    )
    .await;
    assert!(
        made["body"]
            .as_str()
            .unwrap()
            .starts_with("# Harbor sync\n**When** ")
    );
    let copy = app
        .post(format!(
            "/api/lore/notes/{}/duplicate",
            made["id"].as_str().unwrap()
        ))
        .token(&token)
        .await;
    copy.assert_created()
        .assert_json(json!({ "title": "Harbor sync copy", "version": 1 }));
}

#[laravel::test]
async fn a_taken_folder_name_is_named_as_it_is(app: Application) {
    let token = token(&app).await;
    // L-19: the refusal names the folder as it is called.
    app.post("/api/lore/folders")
        .token(&token)
        .json(json!({ "name": "Harbor" }))
        .await
        .assert_created();
    let taken = app
        .post("/api/lore/folders")
        .token(&token)
        .json(json!({ "name": "harbor" }))
        .await;
    taken.assert_unprocessable();
    assert_eq!(
        taken.json()["error"]["fields"]["name"][0],
        "Another folder is called Harbor."
    );
}

#[laravel::test]
async fn an_old_today_note_comes_back_as_a_plain_note(app: Application) {
    let token = token(&app).await;
    // L-7: an old today note restored while a newer one holds its day comes back as a plain note.
    let old = app
        .get("/api/lore/today?date=2026-12-19")
        .token(&token)
        .await
        .json();
    let oid = old["id"].as_str().unwrap();
    app.delete(format!("/api/lore/notes/{oid}"))
        .token(&token)
        .await
        .assert_no_content();
    let newer = app
        .get("/api/lore/today?date=2026-12-19")
        .token(&token)
        .await
        .json();
    assert_ne!(newer["id"], old["id"]);
    let back = app
        .post(format!("/api/lore/notes/{oid}/restore"))
        .token(&token)
        .await;
    back.assert_ok();
    assert!(back.json().get("day").is_none(), "{}", back.json());
    let today = app
        .get("/api/lore/today?date=2026-12-19")
        .token(&token)
        .await
        .json();
    assert_eq!(today["id"], newer["id"]);
}

#[laravel::test]
async fn a_template_fills_in_the_clients_date(app: Application) {
    let token = token(&app).await;
    // L-5: a template's {{date}} is the client's date when it sends one.
    let id_of = template_ids(&app, &token).await;
    let meeting = new_note(
        &app,
        &token,
        json!({ "title": "Sync", "template_id": id_of["Meeting"], "date": "2026-12-20" }),
    )
    .await;
    assert!(
        meeting["body"]
            .as_str()
            .unwrap()
            .contains("**When** Sunday 20 December"),
        "{meeting}"
    );
    app.post("/api/lore/notes")
        .token(&token)
        .json(json!({ "template_id": id_of["Meeting"], "date": "2026-13-01" }))
        .await
        .assert_unprocessable()
        .assert_json(json!({ "error": { "fields": { "date": ["Give the date as YYYY-MM-DD, a day on the calendar."] } } }));
}

#[laravel::test]
async fn the_daily_template_keeps_its_role_when_renamed(app: Application) {
    let token = token(&app).await;
    // L-33: the Daily template stays the Today note's template when renamed.
    let daily = template_ids(&app, &token).await["Daily"].clone();
    save(
        &app,
        &token,
        &daily,
        json!({ "base_version": 1, "title": "My day", "body": "# {{date}}\n## Mine\n" }),
    )
    .await
    .assert_ok();
    let made = app
        .get("/api/lore/today?date=2026-12-21")
        .token(&token)
        .await
        .json();
    assert_eq!(made["body"], "# Monday 21 December\n## Mine\n");
}
