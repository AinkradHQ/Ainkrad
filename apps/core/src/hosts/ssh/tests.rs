use std::collections::BTreeMap;

use ainkrad_protocol::api::Forward;

use super::*;

fn host(hostname: &str, user: Option<&str>, auth: HostAuth) -> Host {
    serde_json::from_value(serde_json::json!({
        "id": "hst_1", "name": "web", "user": user, "hostname": hostname, "port": 2222,
        "auth": auth, "status": "unknown",
        "created_at": "2026-12-17T10:00:00Z", "updated_at": "2026-12-17T10:00:00Z"
    }))
    .unwrap()
}

const KEY: fn() -> HostAuth = || HostAuth::Key {
    key_id: "key_1".to_owned().into(),
};

fn login(host: &Host) -> Login<'_> {
    Login {
        host,
        key: None,
        password: None,
    }
}

#[test]
fn an_agent_host_is_port_user_options_then_the_host_after_dashes() {
    let mut web = host("web.example.com", Some("deploy"), HostAuth::Agent);
    web.forwards = vec![
        Forward {
            local_port: 5432,
            remote_host: "db.internal".into(),
            remote_port: 5432,
        },
        Forward {
            local_port: 8080,
            remote_host: "::1".into(),
            remote_port: 80,
        },
    ];
    web.options = BTreeMap::from([
        ("StrictHostKeyChecking".into(), "accept-new".into()),
        ("ServerAliveInterval".into(), "30".into()),
    ]);
    let exec = command(&login(&web), &[]).unwrap();
    assert_eq!(exec.program, "ssh");
    assert_eq!(
        exec.args,
        [
            "-p",
            "2222",
            "-l",
            "deploy",
            "-L",
            "localhost:5432:db.internal:5432",
            "-L",
            "localhost:8080:[::1]:80",
            "-o",
            "ServerAliveInterval=30",
            "-o",
            "StrictHostKeyChecking=accept-new",
            "--",
            "web.example.com",
        ]
    );
    assert!(exec.files.is_empty());
}

#[test]
fn a_stored_key_is_a_private_file_and_only_that_identity() {
    let web = host("10.0.0.5", None, KEY());
    let exec = command(
        &Login {
            host: &web,
            key: Some("-----BEGIN OPENSSH PRIVATE KEY-----\nx\n-----END OPENSSH PRIVATE KEY-----"),
            password: None,
        },
        &[],
    )
    .unwrap();
    assert_eq!(
        exec.args,
        [
            "-p",
            "2222",
            "-i",
            "{files}/key",
            "-o",
            "IdentitiesOnly=yes",
            "--",
            "10.0.0.5"
        ]
    );
    assert_eq!(exec.files[0].name, "key");
    assert!(
        exec.files[0].content.ends_with("-----\n"),
        "ssh wants the last newline"
    );
    assert!(
        command(&login(&web), &[]).is_err(),
        "a key host without its key"
    );

    let password = host("10.0.0.5", None, HostAuth::Password);
    let exec = command(&login(&password), &[]).unwrap();
    assert_eq!(&exec.args[2..4], ["-o", "PubkeyAuthentication=no"]);
}

#[test]
fn jump_hosts_go_in_a_config_file_each_with_its_own_key() {
    let inner = host("10.0.0.5", Some("app"), HostAuth::Agent);
    let mut bastion = host("bastion.example.com", Some("ops"), KEY());
    bastion.port = 22;
    bastion.options = BTreeMap::from([("StrictHostKeyChecking".into(), "accept-new".into())]);
    let edge = host("edge.example.com", None, HostAuth::Password);
    let jumps = [
        Login {
            host: &bastion,
            key: Some("JUMPKEY"),
            password: None,
        },
        login(&edge),
    ];
    let exec = command(&login(&inner), &jumps).unwrap();
    assert_eq!(
        exec.args,
        [
            "-p",
            "2222",
            "-l",
            "app",
            "-F",
            "{files}/ssh_config",
            "-J",
            "ainkrad-jump-1",
            "--",
            "10.0.0.5"
        ]
    );
    let names: Vec<&str> = exec.files.iter().map(|f| f.name.as_str()).collect();
    assert_eq!(names, ["jump_key_1", "ssh_config"]);
    assert_eq!(exec.files[0].content, "JUMPKEY\n");
    assert_eq!(
        exec.files[1].content,
        "Host ainkrad-jump-1\n  HostName bastion.example.com\n  Port 22\n  User ops\n  \
         IdentityFile \"{files}/jump_key_1\"\n  IdentitiesOnly yes\n  ProxyJump ainkrad-jump-2\n  \
         StrictHostKeyChecking accept-new\n\
         Host ainkrad-jump-2\n  HostName edge.example.com\n  Port 2222\n  PubkeyAuthentication no\n\
         Match all\n  Include ~/.ssh/config\n  Include /etc/ssh/ssh_config\n"
    );
    let four = [login(&edge), login(&edge), login(&edge), login(&edge)];
    assert!(command(&login(&inner), &four).is_err(), "3 jumps at most");
}

#[test]
fn injection_attempts_never_build_a_command() {
    for bad in [
        "-oProxyCommand=sh -c 'id'",
        "web\nProxyCommand id",
        "web example",
        "web;id",
        "$(id)",
        "web\0",
        ".hidden",
        "",
    ] {
        assert!(hostname(bad).is_err(), "{bad:?}");
        assert!(command(&login(&host(bad, None, HostAuth::Agent)), &[]).is_err());
        // A jump host's values go into a config file, line by line: checked the same.
        let jump = host(bad, None, HostAuth::Agent);
        let target = host("ok.example.com", None, HostAuth::Agent);
        assert!(command(&login(&target), &[login(&jump)]).is_err());
    }
    for bad in ["-oProxyCommand=id", "root\n", "a b", "a@b", ""] {
        assert!(user(bad).is_err(), "{bad:?}");
        assert!(command(&login(&host("ok", Some(bad), HostAuth::Agent)), &[]).is_err());
    }
    for (key, value) in [
        ("ProxyCommand", "id"),
        ("LocalCommand", "id"),
        ("PermitLocalCommand", "yes"),
        ("StrictHostKeyChecking", "no"),
        ("Compression", "yes\nProxyCommand id"),
        ("ConnectTimeout", "-1"),
        ("ConnectTimeout", "99999"),
        ("ServerAliveInterval", "3601"),
        ("ConnectTimeout", "0600"),
        ("ConnectTimeout", "+5"),
    ] {
        assert!(option(key, value).is_err(), "{key}={value}");
        let mut web = host("ok", None, HostAuth::Agent);
        web.options = BTreeMap::from([(key.into(), value.into())]);
        assert!(command(&login(&web), &[]).is_err());
    }
    let mut web = host("ok", None, HostAuth::Agent);
    web.forwards = vec![Forward {
        local_port: 1,
        remote_host: "db:5432:evil".into(),
        remote_port: 1,
    }];
    assert!(command(&login(&web), &[]).is_err());
    web.port = 0;
    web.forwards = vec![];
    assert!(command(&login(&web), &[]).is_err());

    assert!(hostname("2001:db8::1").is_ok() && hostname("web-1.example.com").is_ok());
    assert!(user("deploy.bot_1").is_ok());
}

#[test]
fn a_key_behind_three_jump_hosts_with_keys_fits_in_one_exec() {
    use ainkrad_protocol::link::term::MAX_EXEC_FILES;
    let keyed = |name: &str| host(name, None, KEY());
    let (target, a, b, c) = (keyed("t"), keyed("a"), keyed("b"), keyed("c"));
    let with_key = |host| Login {
        host,
        key: Some("K"),
        password: None,
    };
    let jumps = [with_key(&a), with_key(&b), with_key(&c)];
    let exec = command(&with_key(&target), &jumps).unwrap();
    let names: Vec<&str> = exec.files.iter().map(|f| f.name.as_str()).collect();
    assert_eq!(
        names,
        [
            "key",
            "jump_key_1",
            "jump_key_2",
            "jump_key_3",
            "ssh_config"
        ]
    );
    assert_eq!(
        exec.files.len(),
        MAX_EXEC_FILES,
        "the worst case is the cap"
    );
}

#[test]
fn a_stored_password_goes_as_a_private_file_for_the_machines_askpass() {
    let web = host("web", Some("deploy"), HostAuth::Password);
    let with = Login {
        host: &web,
        key: None,
        password: Some(" pass word "),
    };
    let exec = command(&with, &[]).unwrap();
    assert!(exec.askpass);
    assert_eq!(exec.files[0].name, "password");
    assert_eq!(
        exec.files[0].content, " pass word ",
        "as typed, spaces and all"
    );
    assert!(
        !exec.args.iter().any(|a| a.contains("pass word")),
        "never in the arguments"
    );
    // The machine user's own config can't send ssh through a proxy that would be asked too.
    assert_eq!(
        exec.args,
        [
            "-p",
            "2222",
            "-l",
            "deploy",
            "-o",
            "PubkeyAuthentication=no",
            "-o",
            "ProxyJump=none",
            "-o",
            "ProxyCommand=none",
            "--",
            "web"
        ]
    );
    // Without one, or for a host that logs in another way, ssh just asks.
    assert!(!command(&login(&web), &[]).unwrap().askpass);
    let agent = host("web", None, HostAuth::Agent);
    let ignored = Login {
        host: &agent,
        key: None,
        password: Some("x"),
    };
    assert!(command(&ignored, &[]).unwrap().files.is_empty());
}
