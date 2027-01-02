use super::*;
use std::os::unix::fs::PermissionsExt;

fn ask(file: &Path, action: &str, input: &str) -> String {
    let mut out = Vec::new();
    credential(file, action, input.as_bytes(), &mut out).unwrap();
    String::from_utf8(out).unwrap()
}

#[test]
fn a_token_is_asked_for_again_only_near_its_end() {
    let root = tempfile::tempdir().unwrap();
    let now = std::time::UNIX_EPOCH.elapsed().unwrap().as_secs();
    let lend = |expires_at| {
        let github = GitHub {
            token: "ghs_made_up".into(),
            expires_at,
            ..GitHub::default()
        };
        apply(root.path(), Some(&github), false).unwrap();
        ending(root.path())
    };
    assert!(!lend(Some(now + 3600)));
    assert!(lend(Some(now + ASK_WITHIN - 1)));
    assert!(lend(Some(now - 1)));
    // The person's own token doesn't end.
    assert!(!lend(None));
}

#[test]
fn the_helper_answers_for_github_only() {
    let root = tempfile::tempdir().unwrap();
    apply(
        root.path(),
        Some(&GitHub {
            token: "gho_secret".into(),
            owners: [("Harbor-Labs".to_owned(), "gho_harbor".to_owned())].into(),
            identity: Some(ainkrad_protocol::link::GitIdentity {
                name: "Ada Lovelace".into(),
                email: "7+ada@users.noreply.github.com".into(),
            }),
            expires_at: None,
        }),
        false,
    )
    .unwrap();
    let file = token_file(root.path());
    // The job commits as the GitHub account, author and committer both.
    let vars = env(Some(root.path()), Path::new("/bin/ainkrad"));
    assert_eq!(vars["GIT_AUTHOR_NAME"], "Ada Lovelace");
    assert_eq!(
        vars["GIT_COMMITTER_EMAIL"],
        "7+ada@users.noreply.github.com"
    );
    let mode = fs::metadata(&file).unwrap().permissions();
    assert_eq!(
        std::os::unix::fs::PermissionsExt::mode(&mode) & 0o777,
        0o600
    );

    let github = "protocol=https\nhost=github.com\npath=example/demo.git\n\n";
    assert_eq!(
        ask(&file, "get", github),
        "username=x-access-token\npassword=gho_secret\n"
    );
    // A repo of another owner Core has a token for gets that one.
    let harbor = "protocol=https\nhost=github.com\npath=harbor-labs/web.git\n\n";
    assert_eq!(
        ask(&file, "get", harbor),
        "username=x-access-token\npassword=gho_harbor\n"
    );
    assert_eq!(ask(&file, "get", "protocol=https\nhost=gitlab.com\n"), "");
    assert_eq!(ask(&file, "get", "protocol=http\nhost=github.com\n"), "");
    assert_eq!(ask(&file, "store", github), "");

    // `gh` runs through `bin/gh`, which picks the owner's token; the real one is next on PATH.
    let real = root.path().join("real");
    fs::create_dir_all(&real).unwrap();
    fs::write(real.join("gh"), "#!/bin/sh\necho \"$GH_TOKEN $*\"\n").unwrap();
    fs::set_permissions(real.join("gh"), fs::Permissions::from_mode(0o755)).unwrap();
    let vars = env(Some(root.path()), Path::new("/x"));
    // The token is in no environment: `bin/gh` reads it for `gh` alone.
    assert!(!vars.contains_key("GH_TOKEN"), "{vars:?}");
    assert_eq!(token(root.path()).as_deref(), Some("gho_secret"));
    assert_eq!(tokens(root.path()), ["gho_secret", "gho_harbor"]);
    let path = vars["PATH"].split(':').next().unwrap().to_owned();
    let gh = |args: &[&str]| {
        let out = std::process::Command::new("gh")
            .args(args)
            .current_dir(root.path())
            .env("PATH", format!("{path}:{}:/usr/bin:/bin", real.display()))
            .env_remove("GH_TOKEN")
            .output()
            .unwrap();
        String::from_utf8(out.stdout).unwrap()
    };
    assert_eq!(
        gh(&["pr", "list", "-R", "Harbor-Labs/web"]),
        "gho_harbor pr list -R Harbor-Labs/web\n"
    );
    assert_eq!(
        gh(&["pr", "list", "--repo=https://github.com/harbor-labs/web"])
            .split(' ')
            .next(),
        Some("gho_harbor")
    );
    // Another owner, or none: the job's own token.
    assert_eq!(
        gh(&["pr", "list", "-R", "acme/api"]).split(' ').next(),
        Some("gho_secret")
    );
    assert_eq!(
        gh(&["auth", "status"]).split(' ').next(),
        Some("gho_secret")
    );
    // A machine without the real `gh`: the wrapper says so, with how to install it.
    let only = root.path().join("only");
    fs::create_dir_all(&only).unwrap();
    for tool in ["sed", "tr", "awk"] {
        let at = ["/usr/bin", "/bin"].map(|dir| Path::new(dir).join(tool));
        let at = at.iter().find(|at| at.exists()).unwrap();
        std::os::unix::fs::symlink(at, only.join(tool)).unwrap();
    }
    let missing = std::process::Command::new("gh")
        .args(["pr", "list", "-R", "acme/api"])
        .env("PATH", format!("{path}:{}", only.display()))
        .output()
        .unwrap();
    assert_eq!(missing.status.code(), Some(127));
    let said = String::from_utf8(missing.stderr).unwrap();
    assert!(
        said.contains("gh isn't installed on this machine"),
        "{said}"
    );

    // A resumed session keeps it, and gets this version's `bin/gh` over an older one.
    fs::write(root.path().join("bin/gh"), "#!/bin/sh\nexec false\n").unwrap();
    apply(root.path(), None, true).unwrap();
    assert!(file.exists());
    assert_eq!(
        gh(&["auth", "status"]).split(' ').next(),
        Some("gho_secret")
    );
    apply(root.path(), None, false).unwrap();
    assert!(!file.exists() && !owners_file(&file).exists());
    // Without Core's token: no token, and none of the machine's own either.
    let without = env(Some(root.path()), Path::new("/x"));
    assert!(!without.contains_key("GH_TOKEN"), "{without:?}");
    assert_eq!(without["GIT_CONFIG_COUNT"], "1");
    assert_eq!(without["GIT_CONFIG_VALUE_0"], "");
    assert!(without["GH_CONFIG_DIR"].ends_with("/gh"));
    assert_eq!(ask(&file, "get", github), "");
    // A job of its own (a push, a clean) holds its tokens only while it runs.
    let held = hold(
        root.path(),
        "push-7",
        Some(&GitHub {
            token: "gho_push".into(),
            ..GitHub::default()
        }),
    )
    .unwrap();
    assert_eq!(fs::read_to_string(token_file(&held.0)).unwrap(), "gho_push");
    let gone = held.0.clone();
    drop(held);
    assert!(!gone.exists());
    // No job at all (`ainkrad machine clean`): only the machine's own helper is cleared, and
    // no file is read from wherever it runs.
    let mut none = env(None, Path::new("/x"));
    assert_eq!(none.len(), 3, "{none:?}");
    assert_eq!(none["GIT_CONFIG_VALUE_0"], "");
    // One more setting goes after the ones there.
    set(&mut none, "safe.bareRepository", "explicit");
    assert_eq!(none["GIT_CONFIG_COUNT"], "2");
    assert_eq!(none["GIT_CONFIG_KEY_1"], "safe.bareRepository");
    assert_eq!(none["GIT_CONFIG_VALUE_1"], "explicit");
    assert_eq!(none["GIT_CONFIG_VALUE_0"], "");
}

#[test]
fn an_empty_token_is_no_login() {
    let root = tempfile::tempdir().unwrap();
    apply(root.path(), Some(&GitHub::default()), false).unwrap();
    assert_eq!(token(root.path()), None);
    let asked = "protocol=https\nhost=github.com\n\n";
    assert_eq!(ask(&token_file(root.path()), "get", asked), "");
}
