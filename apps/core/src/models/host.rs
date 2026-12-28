use std::collections::BTreeMap;

use ainkrad_protocol::api;
use laravel::db::Json;
use laravel::model::model;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

/// How a host logs in; `key` names its key in `key_id`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum AuthKind {
    Agent,
    Key,
    Password,
}

/// A place you SSH into. No password is ever stored.
#[model]
pub struct Host {
    pub id: String,
    pub name: String,
    pub group_name: Option<String>,
    pub user: Option<String>,
    pub hostname: String,
    pub port: i32,
    pub auth: AuthKind,
    pub key_id: Option<String>,
    pub jump_host_id: Option<String>,
    pub forwards: Json<Vec<api::Forward>>,
    pub options: Json<BTreeMap<String, String>>,
    pub notes: Option<String>,
    pub os: Option<String>,
    pub last_connected_at: Option<Timestamp>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Host {
    /// The port as ssh takes it: the column only ever holds 1 to 65535 (it is saved from a u16).
    pub fn ssh_port(&self) -> u16 {
        self.port as u16
    }

    fn api_auth(&self) -> api::HostAuth {
        match self.auth {
            AuthKind::Agent => api::HostAuth::Agent,
            AuthKind::Password => api::HostAuth::Password,
            // A key login is saved only with its key, which can't go while in use.
            AuthKind::Key => api::HostAuth::Key {
                key_id: self.key_id.clone().unwrap_or_default().into(),
            },
        }
    }

    /// As the API shows it, with its projects and its last check.
    pub fn to_api(
        &self,
        projects: Vec<String>,
        status: api::Reachability,
        checked_at: Option<Timestamp>,
        has_password: bool,
    ) -> api::Host {
        api::Host {
            id: self.id.clone().into(),
            name: self.name.clone(),
            group: self.group_name.clone(),
            user: self.user.clone(),
            hostname: self.hostname.clone(),
            port: self.ssh_port(),
            auth: self.api_auth(),
            jump_host_id: self.jump_host_id.clone().map(Into::into),
            forwards: self.forwards.0.clone(),
            options: self.options.0.clone(),
            projects: projects.into_iter().map(Into::into).collect(),
            notes: self.notes.clone(),
            os: self.os.clone(),
            last_connected_at: self.last_connected_at,
            status,
            checked_at,
            created_at: self.created_at,
            updated_at: self.updated_at,
            has_password,
        }
    }
}
