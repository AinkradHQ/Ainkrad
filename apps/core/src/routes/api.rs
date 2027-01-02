use laravel::auth::Authenticate;
use laravel::http::middleware::{LimitBody, Throttle, Timeout};
use laravel::prelude::*;

use crate::http::guards::{AnyTokens, AppTokens, RunnerTokens};
use crate::http::handlers::{
    autonomy, backups, brain_memories, brain_record, brain_suggestions, brain_writer,
    decider_tests, deciders, decision_answers, decision_kinds, decisions, devices, events, github,
    health, host_connections, hosts, link, logins, lore_folders, lore_notes, lore_pages,
    lore_settings, me, pair, permission_rules, project_page, project_repos, projects, runners,
    session_actions, session_history, session_pulls, sessions, ssh_keys, terminals, updates,
};
use crate::http::middleware::ai_session;

/// Every API route, under `/api` (contracts/openapi.yaml).
pub fn routes(route: &mut Router) {
    route.get("/health", health::show);
    route
        .post("/pair/claim", pair::claim)
        .middleware(Throttle::per_minute(5).bucket("pair-claim"));

    route
        .middleware(Authenticate::via::<AnyTokens>())
        .group(|route| {
            route.get("/me", me::show);
            route.delete("/me", me::destroy);
        });

    route
        .middleware(Authenticate::via::<AppTokens>())
        .group(|route| {
            route.post("/pair/codes", pair::store);
            route.get("/core/backups", backups::index);
            // A dump takes as long as the database is big.
            route
                .post("/core/backups", backups::store)
                .middleware(Timeout::none());
            route.get("/updates", updates::index);
            route.patch("/updates", updates::update);
            route.post("/updates", updates::store);
            route.post("/updates/check", updates::check);
            route.get("/devices", devices::index);
            route.patch("/devices/{device}", devices::update);
            route.delete("/devices/{device}", devices::destroy);
            route.get("/brain", brain_record::show);
            route.get("/brain/record", brain_record::search);
            route.get("/brain/memories", brain_memories::index);
            route.post("/brain/memories", brain_memories::store);
            route.patch("/brain/memories/{id}", brain_memories::update);
            route.delete("/brain/memories/{id}", brain_memories::destroy);
            route.post("/brain/memories/{id}/confirm", brain_memories::confirm);
            route.get("/brain/suggestions", brain_suggestions::index);
            route.get("/brain/writer", brain_writer::show);
            route.put("/brain/writer", brain_writer::update);
            route.post("/brain/changes/{id}/undo", brain_memories::undo);
            route.get("/brain/brief", brain_memories::brief);
            route.get("/decisions", decisions::index);
            route.post("/decisions/{id}/answer", decision_answers::store);
            route.get("/autonomy", autonomy::show);
            route.patch("/autonomy", autonomy::update);
            route.get("/decision-kinds", decision_kinds::index);
            route.patch("/decision-kinds/{id}", decision_kinds::update);
            route.get("/permission-rules", permission_rules::index);
            route.post("/permission-rules", permission_rules::store);
            route.delete("/permission-rules/{id}", permission_rules::destroy);
            route.get("/deciders", deciders::index);
            route.post("/deciders", deciders::store);
            route.put("/deciders/{id}", deciders::update);
            route.delete("/deciders/{id}", deciders::destroy);
            route.post("/deciders/{id}/test", decider_tests::store);
            route.get("/events", events::index);
            route.get("/events/stream", events::stream);
            route.get("/runners", runners::index);
            route.get("/runners/here", runners::here);
            route.post("/runners/here", runners::join_here);
            route.patch("/runners/{device}", runners::update);
            route.post("/runners/{device}/update", runners::update_machine);
            route.post(
                "/runners/{device}/agents/{agent}/install",
                runners::install_agent,
            );
            route.get("/github", github::index);
            route.patch("/github/{id}", github::update);
            route.delete("/github/{id}", github::destroy);
            route.post("/github/login", github::store);
            route.post("/github/token", github::token);
            route.delete("/github/login", github::cancel);
            route.get("/github/repos", github::repos);
            route.get("/github/repos/{owner}/{repo}/branches", github::branches);
            route.get("/logins", logins::index);
            route.post("/logins", logins::store);
            route.put("/logins/{id}", logins::replace);
            route.patch("/logins/{id}", logins::update);
            route.delete("/logins/{id}", logins::destroy);
            route.get("/projects", projects::index);
            route.post("/projects", projects::store);
            route.get("/projects/{project}", projects::show);
            route.patch("/projects/{project}", projects::update);
            route.delete("/projects/{project}", projects::destroy);
            route.get("/projects/{project}/facts", project_page::facts);
            route.get("/projects/{project}/timeline", project_page::timeline);
            route.post("/projects/{project}/repos", project_repos::store);
            route
                .patch(
                    "/projects/{project}/repos/{project_repo}",
                    project_repos::update,
                )
                .scope_bindings();
            route
                .delete(
                    "/projects/{project}/repos/{project_repo}",
                    project_repos::destroy,
                )
                .scope_bindings();
            route
                .delete(
                    "/projects/{project}/repos/{project_repo}/branches",
                    project_page::destroy_branches,
                )
                .scope_bindings();
            route
                .post(
                    "/projects/{project}/repos/{project_repo}/branches",
                    project_page::store_branch,
                )
                .scope_bindings();
            route
                .post(
                    "/projects/{project}/repos/{project_repo}/first-commit",
                    project_page::store_first_commit,
                )
                .scope_bindings();
            route.get("/sessions", sessions::index);
            // Images and files ride base64 in the JSON: the limit follows theirs.
            route
                .post("/sessions", sessions::store)
                .middleware(LimitBody::bytes(crate::session_attachments::MAX_BODY));
            route.get("/sessions/{session}", sessions::show);
            route.patch("/sessions/{session}", sessions::update);
            route.delete("/sessions/{session}", sessions::destroy);
            route.post("/sessions/{session}/restore", sessions::restore);
            route.post("/sessions/{session}/pr", sessions::pr);
            route.get("/sessions/{session}/pr", session_pulls::show);
            route.patch("/sessions/{session}/pr", session_pulls::update);
            route.post("/sessions/{session}/branch", sessions::branch);
            route.post("/sessions/{session}/revert", sessions::revert);
            route.post("/sessions/{session}/rewind", sessions::rewind);
            route.get("/sessions/{session}/updates", session_history::index);
            route.get("/sessions/{session}/diff", session_history::diff);
            route.get("/sessions/{session}/files", session_history::files);
            route
                .post("/sessions/{session}/prompt", session_actions::prompt)
                .middleware(LimitBody::bytes(crate::session_attachments::MAX_BODY));
            route.post("/sessions/{session}/answer", session_actions::answer);
            route.post("/sessions/{session}/cancel", session_actions::cancel);
            route.post("/sessions/{session}/mode", session_actions::mode);
            route.post("/sessions/{session}/config", session_actions::config);
            route.post("/sessions/{session}/end", session_actions::end);
            route.get("/terminals", terminals::index);
            route.post("/terminals", terminals::store);
            route.get("/terminals/lines", terminals::lines);
            route.get("/terminals/{terminal}", terminals::show);
            route.patch("/terminals/{terminal}", terminals::update);
            route.delete("/terminals/{terminal}", terminals::destroy);
            route.post("/terminals/{terminal}/end-if-idle", terminals::end_if_idle);
            route.post("/terminals/{terminal}/signal", terminals::signal);
            route
                .get("/terminals/{terminal}/attach", terminals::attach)
                .middleware(Timeout::none());
            route.get("/hosts", hosts::index);
            route.post("/hosts", hosts::store);
            route.post("/hosts/import", hosts::import);
            route.get("/hosts/{host}", hosts::show);
            route.patch("/hosts/{host}", hosts::update);
            route.delete("/hosts/{host}", hosts::destroy);
            route.post("/hosts/{host}/connect", hosts::connect);
            route.post("/hosts/{host}/check", hosts::check);
            route.post("/hosts/{host}/keys", hosts::keys);
            route.get("/hosts/{host}/connections", host_connections::index);
            route.get("/ssh-keys", ssh_keys::index);
            route.post("/ssh-keys", ssh_keys::store);
            route.delete("/ssh-keys/{id}", ssh_keys::destroy);
            route.get("/lore/folders", lore_folders::index);
            route.post("/lore/folders", lore_folders::store);
            route.patch("/lore/folders/{note_folder}", lore_folders::update);
            route.delete("/lore/folders/{note_folder}", lore_folders::destroy);
            route.post("/lore/folders/{note_folder}/restore", lore_folders::restore);
            route.get("/lore/notes", lore_notes::index);
            // A body is up to 1 MB of text; JSON escaping can grow it, so 4x is allowed.
            route
                .post("/lore/notes", lore_notes::store)
                .middleware(LimitBody::bytes(crate::lore::MAX_REQUEST));
            route.get("/lore/notes/{note}", lore_notes::show);
            route
                .patch("/lore/notes/{note}", lore_notes::update)
                .middleware(LimitBody::bytes(crate::lore::MAX_REQUEST));
            route.delete("/lore/notes/{note}", lore_notes::destroy);
            route.post("/lore/notes/{note}/restore", lore_notes::restore);
            route.post("/lore/notes/{note}/duplicate", lore_notes::duplicate);
            route.get("/lore/notes/{note}/versions", lore_pages::versions);
            route.get("/lore/notes/{note}/versions/{n}", lore_pages::version);
            route.post(
                "/lore/notes/{note}/versions/{n}/restore",
                lore_pages::restore_version,
            );
            route.get("/lore/notes/{note}/links", lore_pages::links);
            route.get("/lore/search", lore_pages::search);
            route.get("/lore/today", lore_pages::today);
            route.delete("/lore/trash", lore_pages::empty_trash);
            route.delete("/lore/trash/{note}", lore_pages::delete_forever);
            route.get("/lore/settings", lore_settings::show);
            route.patch("/lore/settings", lore_settings::update);
        });

    route
        .middleware(Authenticate::via::<RunnerTokens>())
        .group(|route| {
            route
                .get("/runner/link", link::show)
                .middleware(Timeout::none());
            route.post("/runner/logins", logins::store);
            route.put("/runner/logins/{id}", logins::runner_update);
            // AI access: only what an AI Session's tools need, the notes ones through the same
            // handlers as the app's.
            route.middleware(ai_session).group(|route| {
                route.get("/runner/brain/record", brain_record::search_for_session);
                route.get("/runner/lore/folders", lore_folders::index);
                route.get("/runner/lore/search", lore_pages::search);
                route
                    .post("/runner/lore/notes", lore_notes::store)
                    .middleware(LimitBody::bytes(crate::lore::MAX_REQUEST));
                route.get("/runner/lore/notes/{note}", lore_notes::show);
                route
                    .patch("/runner/lore/notes/{note}", lore_notes::update)
                    .middleware(LimitBody::bytes(crate::lore::MAX_REQUEST));
            });
        });

    route.fallback(async || laravel::abort(404));
}
