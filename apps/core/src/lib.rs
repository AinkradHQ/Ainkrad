//! Ainkrad Core: the API server. It holds all state, keeps the event log, pairs devices and
//! routes session work to machines.

mod app;
pub mod background;
pub mod backups;
pub mod brain;
pub mod config;
mod console;
pub mod decisions;
pub mod discovery;
pub mod event_log;
pub mod events;
pub mod github;
pub mod hosts;
pub mod http;
pub mod hub;
pub mod listeners;
pub mod login_switch;
pub mod logins;
pub mod lore;
pub mod machine_clean;
pub mod machine_here;
pub mod machine_update;
pub mod models;
pub mod pairing;
pub mod project_branches;
pub mod project_facts;
pub mod project_repos;
pub mod project_timeline;
pub mod projects;
pub mod routes;
pub mod secrets;
pub mod session_actions;
pub mod session_attachments;
mod session_branches;
pub mod session_decisions;
pub mod session_machine;
pub mod session_pulls;
pub mod session_state;
pub mod session_updates;
pub mod sessions;
pub mod settings;
pub mod ssh_keys;
pub mod terminals;
pub mod testing;
pub mod updates;

pub use app::{configure, create, serving};
