use ainkrad_protocol::api;
use laravel::auth::Authenticatable;
use laravel::hash::PasswordHash;
use laravel::model::model;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::{Deserialize, Serialize};

/// What a device is. Stored as `app` or `runner`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    /// An app or a laptop's CLI.
    App,
    /// A machine that runs AI sessions.
    Runner,
}

impl Kind {
    /// The token prefix, so a leaked token says what it opens.
    pub const fn token_prefix(self) -> &'static str {
        match self {
            Self::App => "ak_app_",
            Self::Runner => "ak_run_",
        }
    }
}

impl From<Kind> for api::DeviceKind {
    fn from(kind: Kind) -> Self {
        match kind {
            Kind::App => Self::App,
            Kind::Runner => Self::Runner,
        }
    }
}

/// An app, a laptop or a machine that holds a token. Revoked devices stay, so their history
/// keeps a name, but their token no longer works.
#[model]
pub struct Device {
    pub id: String,
    pub kind: Kind,
    pub name: String,
    pub platform: String,
    #[serde(skip)]
    pub token_hash: String,
    pub version: Option<String>,
    /// A machine's agents, from its last hello: `[AgentInfo]`.
    pub agents: Option<serde_json::Value>,
    /// How many sessions a machine runs at once, from its last hello.
    pub slots: Option<i32>,
    /// A machine's memory in MB, from its last hello.
    pub memory_mb: Option<i32>,
    /// The tools a machine found on its `PATH`, from its last hello: `[String]`.
    pub tools: Option<serde_json::Value>,
    /// It takes a new GitHub token while a session runs, from its last hello; older machines
    /// don't say.
    pub renews_github: Option<bool>,
    pub last_seen_at: Option<Timestamp>,
    pub revoked_at: Option<Timestamp>,
    /// The API a machine speaks, from its last hello; older machines don't say (API 1).
    pub api: Option<i32>,
    /// How a machine's update is going: `MachineUpdate`, from the machine.
    pub update_state: Option<serde_json::Value>,
    /// The memory a new process could still get there, from its last heartbeat.
    pub free_memory_mb: Option<i32>,
    /// It is short of memory, from its last heartbeat.
    pub low_memory: Option<bool>,
    /// When Core last asked the machine to clean its old workspaces ([`crate::machine_clean`]).
    pub cleaned_at: Option<Timestamp>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Device {
    /// The device as the API shows it.
    pub fn to_api(&self) -> api::Device {
        api::Device {
            id: self.id.clone().into(),
            name: self.name.clone(),
            kind: self.kind.into(),
            platform: self.platform.clone(),
            created_at: self.created_at,
            last_seen_at: self.last_seen_at,
        }
    }
}

impl Device {
    /// A machine as the API shows it, `online` from the hub.
    pub fn to_runner(&self, online: bool) -> api::Runner {
        api::Runner {
            id: self.id.clone().into(),
            name: self.name.clone(),
            platform: self.platform.clone(),
            online,
            agents: self
                .agents
                .clone()
                .and_then(|agents| serde_json::from_value(agents).ok())
                .unwrap_or_default(),
            version: self.version.clone(),
            slots: self.slots.and_then(|n| u32::try_from(n).ok()),
            memory_mb: self.memory_mb.and_then(|n| u64::try_from(n).ok()),
            tools: self
                .tools
                .clone()
                .and_then(|tools| serde_json::from_value(tools).ok()),
            // Only a live machine's memory is known.
            free_memory_mb: (self.free_memory_mb.filter(|_| online))
                .and_then(|mb| u64::try_from(mb).ok()),
            low_memory: online && self.low_memory == Some(true),
            last_seen_at: self.last_seen_at,
            outdated: self.outdated(),
            update: self
                .update_state
                .clone()
                .and_then(|update| serde_json::from_value(update).ok()),
        }
    }

    /// A machine whose API is older than Core's: it gets no new AI Sessions.
    pub fn outdated(&self) -> bool {
        self.version.is_some() && self.api.unwrap_or(1) < ainkrad_protocol::API as i32
    }

    /// A machine waiting for its AI Sessions to finish before it updates.
    pub fn waits_to_update(&self) -> bool {
        self.update_state
            .clone()
            .and_then(|state| serde_json::from_value::<api::MachineUpdate>(state).ok())
            .is_some_and(|update| update.state == api::MachineUpdateState::Waiting)
    }
}

impl Authenticatable for Device {
    type Id = String;

    fn auth_id(&self) -> String {
        self.id.clone()
    }

    /// Devices sign in with a token only.
    fn auth_password(&self) -> Option<&PasswordHash> {
        None
    }

    fn remember_token(&self) -> Option<&str> {
        None
    }
}
