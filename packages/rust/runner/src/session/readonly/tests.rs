use super::{edits_inside, only_reads, parts, runs_inside};
use serde_json::json;

/// A worktree on the disk: a checkout, with a repo of its own in `ainkrad-sandbox`.
fn worktree() -> (tempfile::TempDir, String) {
    let dir = tempfile::tempdir().unwrap();
    for folder in [".git", "src", "ainkrad-sandbox/.git"] {
        std::fs::create_dir_all(dir.path().join(folder)).unwrap();
    }
    let root = format!("{}/", dir.path().display());
    (dir, root)
}

fn shell(command: &str) -> serde_json::Value {
    json!({ "kind": "execute", "rawInput": { "command": command } })
}

#[test]
fn a_bundle_names_its_parts_and_a_command_says_where_it_runs() {
    let (_dir, root) = worktree();
    let bundle = "git status; git switch -c fix/a && cd /etc && ls; cat 'a b.txt' | grep x";
    let named: Vec<(String, bool)> = (parts(&shell(bundle), &root).into_iter())
        .map(|part| (part.command, part.reads))
        .collect();
    let part = |command: &str, reads| (command.to_owned(), reads);
    assert_eq!(
        named,
        [
            part("git status", true),
            part("git switch -c fix/a", false),
            part("cd /etc", false),
            // After a `cd` out of the folder, a look is a look elsewhere.
            part("ls", false),
            part("cat a b.txt", false),
            part("grep x", false),
        ]
    );
    // One command has no parts to name, and neither has one a shell reads more into.
    assert!(parts(&shell("git push origin main"), &root).is_empty());
    assert!(parts(&shell("git status; echo $(id) > x"), &root).is_empty());

    assert!(runs_inside(&shell("git push"), &root));
    let at =
        |cwd: &str| json!({ "kind": "execute", "rawInput": { "command": "git push", "cwd": cwd } });
    assert!(runs_inside(&at(&format!("{root}web")), &root));
    assert!(!runs_inside(&at("/s/work/other"), &root));
    assert!(!runs_inside(&json!({ "kind": "edit" }), &root));
    // Shortened for Core, a program in the folder would read as the one on the machine.
    let bare = root.trim_end_matches('/');
    assert!(runs_inside(
        &shell(&format!("cd {bare} && git push")),
        &root
    ));
    assert!(!runs_inside(&shell(&format!("{root}git push")), &root));
    assert!(!runs_inside(
        &shell(&format!("rtk proxy {root}git push")),
        &root
    ));
}

#[test]
fn looking_runs_and_changing_asks() {
    let (_dir, root) = worktree();
    for reads in [
        "git status",
        "ls -la",
        "cat src/greet.py",
        "cd ainkrad-sandbox && git log --oneline | head -5",
        "grep -rn shout . | wc -l",
        "find . -name '*.py'",
        "cd ainkrad-sandbox && git status --short | head; ls; cat AGENTS.md 2>/dev/null || true",
        "git log --oneline -5 2>&1 | head -3",
        "git log --format='%an <%ae>' | sort | uniq -c",
        "grep -E 'shout|greet' src/greet.py",
        "sed -n '1,40p' src/greet.py",
        "git branch -a",
        "git ls-tree -r HEAD --name-only",
        "git -C ainkrad-sandbox log --oneline main..HEAD",
        "git --no-pager show HEAD:src/greet.py",
        "git remote -v",
        "git stash list",
        "git fetch origin fix/login",
        // Behind the output filter `rtk`.
        "rtk git log --oneline -5",
        "rtk read src/greet.py",
        "rtk proxy ls -la",
        "rtk grep -rn shout .",
        "rtk rg -n shout src",
        "git status -uno",
        "sort -k2 -n names.txt",
        "jq -r .name package.json",
        // GitHub, asked and not told.
        "gh pr view 12 --json title,body",
        "rtk gh pr diff 12",
        "gh run view 99 --log 2>&1 | head -50",
        "gh api /repos/o/r/pulls/1/comments --paginate",
        "gh api repos/o/r/pulls --jq '.[].title'",
        "gh api -H 'Accept: application/vnd.github.diff' repos/o/r/pulls/1",
    ] {
        assert!(only_reads(&shell(reads), &root), "{reads} only reads");
    }
    assert!(only_reads(
        &shell(&format!("cat {root}src/greet.py")),
        &root
    ));
    for changes in [
        "rm -rf build",
        "git commit -m x",
        "git branch -D main",
        "cat a > b",
        "cat a 2>/dev/null > b",
        "echo $(rm x)",
        "find . -delete",
        "python3 -m unittest",
        "ls; rm x",
        "ls\nrm x",
        "git diff --output=x",
        "sort -o x y",
        "sort --compress-program=sh x",
        "rg --pre sh x",
        "find . -fprint0 x",
        "cat 'a",
        // What the shell reads into a word: a redirect glued to it, and brackets that run.
        "echo evil x2>&1foo",
        "echo a 2>&1b",
        "cat a 2>/dev/nullx",
        "cat =(id)",
        "echo *(e:'id':)",
        // A pattern is the names that match it, and zsh reads `=ls` as a path.
        "ls *.rs",
        "rg x --pr* .",
        "find src -d*",
        "cat .?/secret.txt",
        "cat src/[a-z].py",
        "cat =ls",
        // A variable of the shell's own, a written file, names read from a list.
        "printf -v PATH %s bin",
        "printf abc%n HOME",
        "printf %d HOME=3",
        // zsh can read `cd +1` as "the folder before this one".
        "cd +1 && ls",
        // A blank that parts words for a program and not for the shell.
        "sed -n '1,9p;'\rw\r.git/config cfg.txt",
        "cat a\u{b}b",
        "cat a\u{a0}b",
        // Patterns where zsh is set to read them.
        "rg data ^foo",
        "cat a#",
        // Links followed out of the folder.
        "grep -rS x .",
        "ls -RL .",
        "du -aL .",
        "tree -l",
        "diff a b",
        // Another server, named the way git does.
        "gh pr list -R git@evil.example:o/r -S text",
        "gh repo view git@evil.example:o/r",
        "uniq - -s",
        "uniq - --pre=sh",
        "find src -name 1 -rm",
        "find . -files0-from x",
        "find -L . -name x",
        "file -C -m mg",
        "file -f names.txt",
        "sort --files0-from=-",
        "wc --files0-from=-",
        "du --files0=-",
        "jq -n -L . 'include \"m\"; f'",
        "jq 'import \"./m\" as m; m::f' a.json",
        // Links followed out of the folder.
        "grep -R shout .",
        "rg -L shout",
        "diff -r a b",
        // Another server than GitHub.
        "gh repo view evil.example/some/data",
        "gh pr view 1 -R evil.example/o/r",
        "gh pr view https://evil.example/o/r/pull/1",
        // A flag joined to others, or cut short.
        "sort -uo out in",
        "sort --outp=x y",
        "tree -o out",
        "tree -ao out",
        "tree -R",
        "rg --hostname-bin=./x shout",
        "uniq a b",
        "uniq -- -in -out",
        "jq -n env",
        "jq -f filter.jq a.json",
        "sed -i s/a/b/ x",
        "sed -n '1,5w out' x",
        "git branch new",
        "git tag v1",
        "git stash",
        "git remote add x y",
        "git -c core.fsmonitor=x status",
        "git grep -Oless x",
        "git grep -nO'rm -rf src;' x",
        "git grep --open-files='less' x",
        "git diff --outp=x",
        "git fetch origin main:main",
        "git fetch https://example.com/x.git",
        "git -C ainkrad-sandbox diff --no-index a b",
        "rtk run rm -rf x",
        "rtk env",
        "rtk proxy rm x",
        // Its own subcommands run what follows them.
        "rtk test rm -rf src",
        "rtk err rm x",
        "rtk proxy rtk test rm x",
        "rtk grep --pre sh x",
        "gh pr merge 12",
        "gh pr view 12 --web",
        "gh api -X DELETE repos/o/r",
        "gh api -iX DELETE repos/o/r",
        "gh api -if title=x repos/o/r/issues",
        "gh api -H 'X-Made-Up: 1' repos/o/r",
        "gh api repos/o/r -H",
        "gh api https://example.com/x",
        "gh api repos/o/r --jq env.GH_TOKEN",
        "gh pr view 12 --json title --jq env",
        "gh pr view 12 -cw",
        "gh api repos/o/r/issues -f title=x",
        "gh api graphql -f query=x",
        "gh auth token",
    ] {
        assert!(!only_reads(&shell(changes), &root), "{changes} asks");
    }
    // A read names what it reads; a search without a folder looks through its own.
    assert!(!only_reads(&json!({ "kind": "read" }), &root));
    let search = json!({ "kind": "search", "rawInput": { "pattern": "fn main" } });
    assert!(only_reads(&search, &root));
    // A command an agent calls a read is checked as the command it is.
    let read = |command: &str| json!({ "kind": "read", "rawInput": { "command": command } });
    assert!(only_reads(&read("cat src/greet.py"), &root));
    assert!(!only_reads(&read("cat /etc/passwd"), &root));
    assert!(!only_reads(
        &json!({ "kind": "read", "rawInput": { "command": ["rm", "x"] } }),
        &root
    ));
    assert!(!only_reads(&json!({ "kind": "edit" }), &root));
    assert!(!only_reads(&json!({ "kind": "execute" }), &root));
}

#[test]
fn looking_outside_the_worktree_asks() {
    let (_dir, root) = worktree();
    for outside in [
        "cat ~/.ssh/id_rsa",
        "cat /etc/passwd",
        "cd /tmp && ls",
        "cd .. && ls",
        "cat ../ses_2/a.rs",
        "cat src/../../ses_2/a.rs",
        "cd",
        "cd -",
        "grep --file=/etc/passwd x",
        "grep -f/etc/passwd x",
        "cd src || cat ../x",
        "cat </etc/passwd",
        "cat {/etc/passwd,x}",
        r"cat \/etc/passwd",
        "rtk read ~/.ssh/id_rsa",
        "rtk read /etc/passwd",
        "git -C /tmp log",
        "grep -E 'a|b' /etc/passwd",
        "cat '../ses_2/a.rs'",
    ] {
        assert!(!only_reads(&shell(outside), &root), "{outside} asks");
    }
    let sibling = format!("ls {}0", root.trim_end_matches('/'));
    assert!(!only_reads(&shell(&sibling), &root));
    let read = |path: &str| json!({ "kind": "read", "rawInput": { "file_path": path }, "locations": [{ "path": path }] });
    assert!(only_reads(&read(&format!("{root}src/a.rs")), &root));
    assert!(!only_reads(&read("/etc/passwd"), &root));
    assert!(!only_reads(&read("~/.ssh/id_rsa"), &root));
    let search = json!({ "kind": "search", "rawInput": { "path": "/etc" } });
    assert!(!only_reads(&search, &root));
    // Under a name this code doesn't know, and as more than text.
    let named = json!({ "kind": "search", "rawInput": { "dir_path": "/etc" } });
    assert!(!only_reads(&named, &root));
    let listed = json!({ "kind": "read", "rawInput": { "paths": ["src/a.rs", "../x"] } });
    assert!(!only_reads(&listed, &root));
    let untold = json!({ "kind": "read", "rawInput": { "path": ["/etc/passwd"] } });
    assert!(!only_reads(&untold, &root));
    let glob = json!({ "kind": "search", "rawInput": { "pattern": "/etc/*" } });
    assert!(!only_reads(&glob, &root));
    let grep = json!({ "kind": "search", "rawInput": { "pattern": "fn main", "path": root } });
    assert!(only_reads(&grep, &root));
    let elsewhere = json!({ "kind": "execute", "rawInput": { "command": "ls", "cwd": "/tmp" } });
    assert!(!only_reads(&elsewhere, &root));
}

#[test]
fn a_symlink_out_of_the_worktree_asks() {
    let root = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    std::fs::write(outside.path().join("secret"), "x").unwrap();
    std::fs::write(root.path().join("mine"), "x").unwrap();
    std::os::unix::fs::symlink(outside.path(), root.path().join("out")).unwrap();
    let root = format!("{}/", root.path().display());
    assert!(only_reads(&shell("cat mine"), &root));
    assert!(!only_reads(&shell("cat out/secret"), &root));
    assert!(!only_reads(&shell("cd out && ls"), &root));
}

#[test]
fn a_link_inside_the_worktree_and_a_repo_laid_out_in_it_ask() {
    let (dir, root) = worktree();
    let at = |name: &str| dir.path().join(name);
    for folder in ["a", "b/c", "docs/x/sub"] {
        std::fs::create_dir_all(at(folder)).unwrap();
    }
    std::os::unix::fs::symlink("../../a", at("b/c/l")).unwrap();
    assert!(only_reads(&shell("cat b/c/l/x"), &root));
    // A program follows `..` on the disk: past the link it is above the worktree.
    assert!(!only_reads(&shell("cat b/c/l/../../sec"), &root));
    // And the shell by name: after a `cd` through a link the two mean different places.
    assert!(!only_reads(&shell("cd b/c/l && cat ../x"), &root));

    // Git reads its paths from where `-C` leads, not from where it was started.
    let moved = json!({ "kind": "execute", "rawInput": { "command": "git -C .. diff ../sec1 ../sec2", "cwd": "a" } });
    assert!(!only_reads(&moved, &root));
    let stays =
        json!({ "kind": "execute", "rawInput": { "command": "git -C .. diff a/x", "cwd": "a" } });
    assert!(only_reads(&stays, &root));

    // A folder laid out like a repo of its own has settings git would run.
    std::fs::write(at("docs/x/HEAD"), "ref: refs/heads/main").unwrap();
    assert!(only_reads(&shell("cd docs && git status"), &root));
    for runs in [
        "cd docs/x && git status",
        "git -C docs/x status",
        "git -C docs/x/sub log",
        "cd docs/x/sub; git log",
    ] {
        assert!(!only_reads(&shell(runs), &root), "{runs} asks");
    }
}

#[test]
fn only_a_plain_edit_inside_the_worktree_is_one_core_may_answer() {
    let dir = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(dir.path().join("src")).unwrap();
    std::fs::create_dir_all(dir.path().join("docs")).unwrap();
    std::fs::write(dir.path().join("src/greet.py"), "x").unwrap();
    std::fs::write(dir.path().join("AGENTS.md"), "x").unwrap();
    let link = |to: &str, name: &str| {
        std::os::unix::fs::symlink(to, dir.path().join(name)).unwrap();
    };
    link(outside.path().to_str().unwrap(), "out");
    link("../AGENTS.md", "docs/guide.md");
    link("/nowhere/new", "dangling");
    let root = format!("{}/", dir.path().display());
    let edit = |path: &str| json!({ "kind": "edit", "rawInput": { "file_path": path }, "locations": [{ "path": path }] });
    let inside = format!("{root}src/greet.py");
    for plain in [
        inside.as_str(),
        "src/greet.py",
        "src/new/deep/a.rs",
        "notes.txt",
    ] {
        assert!(edits_inside(&edit(plain), &root), "{plain} is a plain edit");
    }
    let git_hook = format!("{root}.git/hooks/pre-commit");
    for asks in [
        "/etc/hosts",
        "../ses_2/src/a.rs",
        "docs/../src/greet.py",
        "~/.zshrc",
        "",
        ".",
        "file:///etc/hosts",
        // Through a link: out of the folder, to a file that runs by itself, to nowhere.
        "out/.zshenv",
        "docs/guide.md",
        "dangling",
        git_hook.as_str(),
        "src/.GIT/config",
        ".github/workflows/ci.yml",
        "AGENTS.md",
        "AGENT\u{17f}.md",
        "web/package.json",
        ".claude/settings.json",
        "opencode.json",
        ".env.local",
        ".cargo/config.toml",
        "Makefile",
        "Jenkinsfile",
        "Dockerfile.dev",
        "composer.json",
        ".mcp.json",
        "deploy/server.pem",
        "web/vite.config.ts",
        "Package.swift",
        "id_ed25519",
    ] {
        assert!(!edits_inside(&edit(asks), &root), "{asks} asks");
    }
    // One path outside is enough, in its locations or in its diff.
    let two = json!({ "kind": "edit", "rawInput": { "file_path": "src/a.rs" }, "locations": [{ "path": "/etc/hosts" }] });
    assert!(!edits_inside(&two, &root));
    let diff = json!({ "kind": "edit", "rawInput": { "file_path": "src/a.rs" },
        "content": [{ "type": "diff", "path": "Makefile", "newText": "x" }] });
    assert!(!edits_inside(&diff, &root));
    let unreadable = json!({ "kind": "edit", "rawInput": { "file_path": "src/a.rs" }, "locations": [{ "path": 7 }] });
    assert!(!edits_inside(&unreadable, &root));
    // A patch names its files only as places: what it does to them isn't said, so it asks.
    let patch = json!({ "kind": "edit", "locations": [{ "path": "src/greet.py" }] });
    assert!(!edits_inside(&patch, &root));
    assert!(!edits_inside(
        &json!({ "kind": "edit", "rawInput": {} }),
        &root
    ));
    // Deleting, moving and running are never plain edits, and nothing is in a folder that
    // isn't there.
    for kind in ["delete", "move", "execute", "other"] {
        let step = json!({ "kind": kind, "rawInput": { "file_path": "src/a.rs" } });
        assert!(!edits_inside(&step, &root), "{kind} asks");
    }
    assert!(!edits_inside(&edit("src/a.rs"), "/s/work/ses_1/"));
}
