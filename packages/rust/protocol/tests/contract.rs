//! `contracts/openapi.yaml` and these Rust types are written by hand, so this test keeps them in
//! step: every response example in the schema must parse into the Rust type its schema names.
#![allow(
    clippy::expect_used,
    reason = "a test: a broken schema file should fail loudly"
)]

use ainkrad_protocol::api;
use serde::de::DeserializeOwned;
use serde_json::Value;

fn spec() -> Value {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../contracts/openapi.yaml"
    );
    let text = std::fs::read_to_string(path).expect("contracts/openapi.yaml");
    serde_norway::from_str(&text).expect("valid YAML")
}

/// Follows a local `$ref` (`#/components/...`).
fn resolve<'a>(spec: &'a Value, node: &'a Value) -> &'a Value {
    match node.get("$ref").and_then(Value::as_str) {
        Some(reference) => {
            let target = reference
                .trim_start_matches("#/")
                .split('/')
                .fold(spec, |node, part| &node[part]);
            resolve(spec, target)
        }
        None => node,
    }
}

fn parses<T: DeserializeOwned>(example: &Value) -> Result<(), String> {
    serde_json::from_value::<T>(example.clone())
        .map(|_| ())
        .map_err(|e| e.to_string())
}

/// The Rust type for a named schema, or `None` for schemas with no Rust twin.
fn parse_as(schema: &str, example: &Value) -> Option<Result<(), String>> {
    Some(match schema {
        "Health" => parses::<api::Health>(example),
        "Error" => parses::<api::ApiError>(example),
        "Device" => parses::<api::Device>(example),
        "Paired" => parses::<api::Paired>(example),
        "PairCode" => parses::<api::PairCode>(example),
        "Me" => parses::<api::Me>(example),
        "Project" => parses::<api::Project>(example),
        "ProjectRepo" => parses::<api::ProjectRepo>(example),
        "Runner" => parses::<api::Runner>(example),
        "GitHubConnection" => parses::<api::GitHubConnection>(example),
        "AgentInfo" => parses::<api::AgentInfo>(example),
        "Session" => parses::<api::Session>(example),
        "Ask" => parses::<api::Ask>(example),
        "SessionState" => parses::<api::SessionState>(example),
        "SessionUpdateRow" => parses::<api::SessionUpdateRow>(example),
        "Event" => parses::<api::Event>(example),
        "ProjectFacts" => parses::<api::ProjectFacts>(example),
        "Timeline" => parses::<api::Timeline>(example),
        "DeletedBranches" => parses::<api::DeletedBranches>(example),
        "BranchRef" => parses::<api::BranchRef>(example),
        "Terminal" => parses::<api::Terminal>(example),
        "TerminalFolder" => parses::<api::TerminalFolder>(example),
        "TerminalLine" => parses::<api::TerminalLine>(example),
        "Host" => parses::<api::Host>(example),
        "SshKey" => parses::<api::SshKey>(example),
        "HostConnection" => parses::<api::HostConnection>(example),
        "NoteFolder" => parses::<api::NoteFolder>(example),
        "NoteSummary" => parses::<api::NoteSummary>(example),
        "Note" => parses::<api::Note>(example),
        "NoteConflict" => parses::<api::NoteConflict>(example),
        "NoteVersion" => parses::<api::NoteVersion>(example),
        "NoteVersionBody" => parses::<api::NoteVersionBody>(example),
        "NoteHit" => parses::<api::NoteHit>(example),
        "BrainStatus" => parses::<api::BrainStatus>(example),
        "RecordHit" => parses::<api::RecordHit>(example),
        "Memory" => parses::<api::Memory>(example),
        "MemoryChanged" => parses::<api::MemoryChanged>(example),
        "Brief" => parses::<api::Brief>(example),
        "NoteLinks" => parses::<api::NoteLinks>(example),
        "TrashEmptied" => parses::<api::TrashEmptied>(example),
        "CoreBackup" => parses::<api::CoreBackup>(example),
        "BackupRun" => parses::<api::BackupRun>(example),
        "CoreBackups" => parses::<api::CoreBackups>(example),
        "Decision" => parses::<api::Decision>(example),
        "DecisionKind" => parses::<api::DecisionKind>(example),
        "Autonomy" => parses::<api::Autonomy>(example),
        _ => return None,
    })
}

/// Checks `example` against `schema`, descending through arrays, objects and `allOf`.
fn check(
    spec: &Value,
    schema: &Value,
    example: &Value,
    at: &str,
    checked: &mut usize,
    failures: &mut Vec<String>,
) {
    if let Some(name) = schema
        .get("$ref")
        .and_then(Value::as_str)
        .and_then(|r| r.rsplit('/').next())
        && let Some(result) = parse_as(name, example)
    {
        *checked += 1;
        if let Err(error) = result {
            failures.push(format!("{at}: {name}: {error}"));
        }
        return;
    }
    let schema = resolve(spec, schema);
    for part in schema["allOf"].as_array().into_iter().flatten() {
        check(spec, part, example, at, checked, failures);
    }
    if let (Some(items), Some(elements)) = (schema.get("items"), example.as_array()) {
        for element in elements {
            check(spec, items, element, at, checked, failures);
        }
    }
    if let (Some(properties), Some(object)) =
        (schema["properties"].as_object(), example.as_object())
    {
        for (key, property) in properties {
            if let Some(value) = object.get(key) {
                check(
                    spec,
                    property,
                    value,
                    &format!("{at}.{key}"),
                    checked,
                    failures,
                );
            }
        }
    }
}

#[test]
fn every_response_example_parses_into_its_rust_type() {
    let spec = spec();
    let (mut checked, mut failures) = (0, Vec::new());
    for (path, operations) in spec["paths"].as_object().expect("paths") {
        for (method, operation) in operations.as_object().into_iter().flatten() {
            for (status, response) in operation["responses"].as_object().into_iter().flatten() {
                let Some(media) = resolve(&spec, response)["content"].get("application/json")
                else {
                    continue;
                };
                let at = format!("{method} {path} {status}");
                let examples = media.get("example").into_iter().cloned().chain(
                    media["examples"]
                        .as_object()
                        .into_iter()
                        .flatten()
                        .map(|(_, named)| resolve(&spec, named)["value"].clone()),
                );
                for example in examples {
                    check(
                        &spec,
                        &media["schema"],
                        &example,
                        &at,
                        &mut checked,
                        &mut failures,
                    );
                }
            }
        }
    }
    assert!(
        failures.is_empty(),
        "examples that don't parse:\n{}",
        failures.join("\n")
    );
    assert!(
        checked >= 30,
        "only {checked} examples were checked; is the walk broken?"
    );
}
