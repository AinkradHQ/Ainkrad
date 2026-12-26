use std::collections::BTreeMap;

use ainkrad_protocol::api::{self, Forward, MAX_CELLS};
use ainkrad_protocol::link::HostKeysReply;
use laravel::prelude::*;
use laravel::validation::{InvalidInput, Rule, Rules, Sometimes, ValidatesRequest};

use crate::hosts::{self, Draft};
use crate::models::{AuthKind, Device, Host, Kind};
use crate::terminals;

/// `POST /api/hosts`, and each item of `POST /api/hosts/import`.
#[laravel::input]
pub struct NewHost {
    #[validate(max_length(100), not_regex(r"[\x00-\x1f\x7f]").message("A name can't hold control characters."))]
    name: Option<String>,
    #[validate(max_length(100), not_regex(r"[\x00-\x1f\x7f]").message("A group can't hold control characters."))]
    group: Option<String>,
    #[validate(max_length(64))]
    user: Option<String>,
    #[validate(required.message("Give the host name or IP address to connect to."), max_length(253))]
    hostname: String,
    #[validate(min_value(1).message("A port is a number from 1 to 65535."), invalid = "A port is a number from 1 to 65535.")]
    port: Option<u16>,
    auth: Option<AuthInput>,
    #[validate(max_length(64))]
    jump_host_id: Option<String>,
    /// Its jump host by name (an import's ProxyJump).
    #[validate(max_length(100))]
    jump_host: Option<String>,
    #[validate(max_items(16))]
    #[serde(default)]
    forwards: Vec<ForwardInput>,
    #[serde(default)]
    options: BTreeMap<String, String>,
    #[validate(max_items(100), distinct)]
    #[serde(default)]
    projects: Vec<String>,
    #[validate(max_length(5000))]
    notes: Option<String>,
    #[validate(max_length(50), not_regex(r"[\x00-\x1f\x7f]").message("An OS hint can't hold control characters."))]
    os: Option<String>,
    /// Write-only: stored encrypted, never sent back (see `hosts::passwords`).
    #[validate(max_length(1024), not_regex(r"[\x00-\x1f\x7f]").message("A password can't hold control characters."))]
    password: Option<String>,
}

#[laravel::input]
pub struct AuthInput {
    #[validate(required)]
    kind: AuthKind,
    #[validate(max_length(64))]
    key_id: Option<String>,
}

#[laravel::input]
pub struct ForwardInput {
    #[validate(required.message("Give the forward's local port."), min_value(1).message("A port is a number from 1 to 65535."), invalid = "A port is a number from 1 to 65535.")]
    local_port: u16,
    #[validate(required.message("Give the host the forward reaches, as the far end sees it."), max_length(253))]
    remote_host: String,
    #[validate(required.message("Give the forward's far port."), min_value(1).message("A port is a number from 1 to 65535."), invalid = "A port is a number from 1 to 65535.")]
    remote_port: u16,
}

impl From<ForwardInput> for Forward {
    fn from(f: ForwardInput) -> Self {
        Self {
            local_port: f.local_port,
            remote_host: f.remote_host,
            remote_port: f.remote_port,
        }
    }
}

impl ValidatesRequest for NewHost {
    async fn authorize(request: &Request) -> laravel::Result<bool> {
        request.authenticated().await
    }
}

impl From<NewHost> for Draft {
    fn from(input: NewHost) -> Self {
        let auth = input.auth.unwrap_or(AuthInput {
            kind: AuthKind::Agent,
            key_id: None,
        });
        Self {
            name: input.name.unwrap_or_else(|| input.hostname.clone()),
            group: input.group,
            user: input.user,
            hostname: input.hostname,
            port: input.port.unwrap_or(22),
            auth: auth.kind,
            key_id: auth.key_id,
            jump_host_id: input.jump_host_id,
            jump_host: input.jump_host,
            forwards: input.forwards.into_iter().map(Into::into).collect(),
            options: input.options,
            projects: input.projects,
            notes: input.notes,
            os: input.os,
            password: input.password.map(Some),
        }
    }
}

/// `PATCH /api/hosts/{host}`: what is sent changes; `null` or `""` clears an optional field.
#[laravel::input]
#[validate(authenticated)]
pub struct EditHost {
    #[validate(required.message("Give the host a name."), max_length(100), not_regex(r"[\x00-\x1f\x7f]").message("A name can't hold control characters."))]
    name: Sometimes<String>,
    #[validate(max_length(100), not_regex(r"[\x00-\x1f\x7f]").message("A group can't hold control characters."))]
    group: Sometimes<Option<String>>,
    #[validate(max_length(64))]
    user: Sometimes<Option<String>>,
    #[validate(required.message("Give the host name or IP address to connect to."), max_length(253))]
    hostname: Sometimes<String>,
    #[validate(min_value(1).message("A port is a number from 1 to 65535."), invalid = "A port is a number from 1 to 65535.")]
    port: Sometimes<u16>,
    auth: Sometimes<AuthInput>,
    #[validate(max_length(64))]
    jump_host_id: Sometimes<Option<String>>,
    #[validate(max_items(16))]
    forwards: Sometimes<Vec<ForwardInput>>,
    options: Sometimes<BTreeMap<String, String>>,
    #[validate(max_items(100), distinct)]
    projects: Sometimes<Vec<String>>,
    #[validate(max_length(5000))]
    notes: Sometimes<Option<String>>,
    #[validate(max_length(50), not_regex(r"[\x00-\x1f\x7f]").message("An OS hint can't hold control characters."))]
    os: Sometimes<Option<String>>,
    /// Write-only; absent keeps it, `""` or `null` clears it: stored encrypted, never sent back (see `hosts::passwords`).
    #[validate(max_length(1024), not_regex(r"[\x00-\x1f\x7f]").message("A password can't hold control characters."))]
    password: Sometimes<Option<String>>,
}

impl EditHost {
    /// The edit merged over the host's current values.
    fn over(self, mut draft: Draft) -> Draft {
        fn set<T>(field: &mut T, sent: Sometimes<T>) {
            if let Sometimes::Present(value) = sent {
                *field = value;
            }
        }
        set(&mut draft.name, self.name);
        set(&mut draft.group, self.group);
        set(&mut draft.user, self.user);
        set(&mut draft.hostname, self.hostname);
        set(&mut draft.port, self.port);
        if let Sometimes::Present(auth) = self.auth {
            draft.auth = auth.kind;
            draft.key_id = auth.key_id;
        }
        set(&mut draft.jump_host_id, self.jump_host_id);
        if let Sometimes::Present(forwards) = self.forwards {
            draft.forwards = forwards.into_iter().map(Into::into).collect();
        }
        set(&mut draft.options, self.options);
        set(&mut draft.projects, self.projects);
        set(&mut draft.notes, self.notes);
        set(&mut draft.os, self.os);
        if let Sometimes::Present(password) = self.password {
            draft.password = Some(password);
        }
        draft
    }
}

#[laravel::input]
#[validate(authenticated)]
pub struct Import {
    #[validate(required, max_items(200))]
    hosts: Vec<NewHost>,
}

#[laravel::input]
pub struct Connect {
    #[validate(required, exists(Device::id, filter = Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null()).message("Pick a machine that is joined to this Core."))]
    runner_id: String,
    /// 1 to [`MAX_CELLS`] (see `rules`).
    #[validate(required, min_value(1))]
    cols: u16,
    #[validate(required, min_value(1))]
    rows: u16,
}

impl ValidatesRequest for Connect {
    async fn authorize(request: &Request) -> laravel::Result<bool> {
        request.authenticated().await
    }

    async fn rules(&self, _request: &Request, rules: Rules) -> laravel::Result<Rules> {
        Ok(rules
            .field("cols", [Rule::max_value(MAX_CELLS)])
            .field("rows", [Rule::max_value(MAX_CELLS)]))
    }
}

#[laravel::input]
#[validate(authenticated)]
pub struct Check {
    #[validate(exists(Device::id, filter = Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null()).message("Pick a machine that is joined to this Core."))]
    runner_id: Option<String>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct Keys {
    #[validate(exists(Device::id, filter = Device::kind.eq(Kind::Runner) & Device::revoked_at.is_null()).message("Pick a machine that is joined to this Core."))]
    runner_id: Option<String>,
    #[validate(bail, max_items(16), each(max_length(128)))]
    trust: Option<Vec<String>>,
}

/// `GET /api/hosts`.
pub async fn index() -> laravel::Result<Json<Vec<api::Host>>> {
    Ok(Json(hosts::list().await?))
}

/// `POST /api/hosts`.
pub async fn store(Valid(input): Valid<NewHost>) -> laravel::Result<(StatusCode, Json<api::Host>)> {
    let drafts = vec![Draft::from(input).tidy()];
    hosts::validate(&drafts, |_| String::new(), None).await?;
    let host = hosts::create(drafts).await?.remove(0);
    Ok((StatusCode::CREATED, Json(host)))
}

/// `POST /api/hosts/import`: all or none.
pub async fn import(
    Valid(input): Valid<Import>,
) -> laravel::Result<(StatusCode, Json<Vec<api::Host>>)> {
    // The framework trims strings it doesn't know are passwords, so a nested one would be
    // stored changed: an import carries none, and a host gets its password once it's added.
    let mut errors = InvalidInput::new();
    for (i, host) in input.hosts.iter().enumerate() {
        if host.password.is_some() {
            let why = "Set a host's password after the import: an import doesn't carry one.";
            errors.add(format!("hosts.{i}.password"), why);
        }
    }
    if !errors.is_empty() {
        return Err(errors.into());
    }
    let drafts: Vec<Draft> = input
        .hosts
        .into_iter()
        .map(|h| Draft::from(h).tidy())
        .collect();
    hosts::validate(&drafts, |i| format!("hosts.{i}."), None).await?;
    Ok((StatusCode::CREATED, Json(hosts::create(drafts).await?)))
}

/// `GET /api/hosts/{host}`.
pub async fn show(host: Host) -> laravel::Result<Json<api::Host>> {
    Ok(Json(hosts::show(&host).await?))
}

/// `PATCH /api/hosts/{host}`.
pub async fn update(
    mut host: Host,
    Valid(input): Valid<EditHost>,
) -> laravel::Result<Json<api::Host>> {
    let draft = input.over(Draft::of(&host).await?).tidy();
    let drafts = [draft];
    hosts::validate(&drafts, |_| String::new(), Some(&host.id)).await?;
    let [draft] = drafts;
    Ok(Json(hosts::edit(&mut host, draft).await?))
}

/// `DELETE /api/hosts/{host}`.
pub async fn destroy(host: Host) -> laravel::Result<StatusCode> {
    hosts::delete(host).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `POST /api/hosts/{host}/connect`: a terminal running ssh to it.
pub async fn connect(
    host: Host,
    Valid(input): Valid<Connect>,
) -> laravel::Result<(StatusCode, Json<api::Terminal>)> {
    let terminal = hosts::connect(&host, input.runner_id, input.cols, input.rows).await?;
    Ok((StatusCode::CREATED, Json(terminals::show(&terminal).await?)))
}

/// `POST /api/hosts/{host}/keys`.
pub async fn keys(host: Host, Valid(input): Valid<Keys>) -> laravel::Result<Json<HostKeysReply>> {
    Ok(Json(
        hosts::keys::keys(&host, input.runner_id, input.trust.unwrap_or_default()).await?,
    ))
}

/// `POST /api/hosts/{host}/check`.
pub async fn check(host: Host, Valid(input): Valid<Check>) -> laravel::Result<Json<api::Host>> {
    Ok(Json(hosts::check(&host, input.runner_id).await?))
}
