import AinkradKit
import Foundation
import Testing

@testable import AinkradMac

/// A step reads as one plain sentence, whatever the agent sent, and a finished run as one line.
@MainActor
struct StepSentenceTests {
    /// A timeline of tool calls and asks in Core's stored row shape, one second apart.
    private func timeline(_ rows: [(kind: String, data: [String: Any])]) throws -> SessionTimeline {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try rows.enumerated().map { index, row in
            let json: [String: Any] = [
                "seq": index + 1, "at": "2027-01-02T10:00:\(String(format: "%02d", index))Z", "kind": row.kind,
                "data": row.data,
            ]
            return try decoder.decode(SessionUpdateRow.self, from: JSONSerialization.data(withJSONObject: json))
        }
        return SessionTimeline(rows: decoded)
    }

    private func call(
        _ id: String, _ title: String, _ kind: String, status: String = "completed", path: String? = nil,
        input: [String: Any] = [:]
    ) -> (kind: String, data: [String: Any]) {
        var data: [String: Any] = [
            "sessionUpdate": "tool_call", "toolCallId": id, "title": title, "kind": kind, "status": status,
        ]
        if !input.isEmpty { data["rawInput"] = input }
        if let path { data["locations"] = [["path": path]] }
        return ("acp", data)
    }

    private func run(_ id: String, _ command: String, status: String = "completed") -> (
        kind: String, data: [String: Any]
    ) {
        call(id, command, "execute", status: status, input: ["command": command])
    }

    @Test(arguments: [
        ("cd services/web && pnpm test --filter auth -- --runInBand 2>&1 | tail -20", "Ran the tests"),
        (#"bash -lc "cargo test -p api""#, "Ran the tests"),
        (#"grep -rnE "setCookie|Set-Cookie" src --include=*.ts"#, "Searched the code"),
        ("rg -n sessionCookie src", "Searched for sessionCookie"),
        ("npm install left-pad", "Installed packages"),
        ("npm install testcontainers", "Installed packages"),
        ("cargo build -p test-utils", "Built the project"),
        ("git -C api status --short", "Checked what changed"),
        (#"git add -A && git commit -m "fix: login; then push" && git push"#, "Committed the changes"),
        ("git log --oneline | head -5", "Read the history"),
        ("sed -n '1,60p' src/auth/login.ts", "Read login.ts"),
        ("cat src/a.ts src/b.ts", "Read 2 files"),
        (#"echo "=== jest ==="; sed -n '1,60p' "$L""#, "Read a file"),
        ("set -euo pipefail; pnpm test 2>&1", "Ran the tests"),
        ("echo done > notes/out.txt", "Wrote out.txt"),
        ("sed -n '1p' a.ts > first.txt", "Wrote first.txt"),
        ("cat a.ts 2> err.log", "Wrote err.log"),
        (#"echo ">>> Running tests"; cat a.ts"#, "Read a.ts"),
        ("echo \"<< start\"\nrm -rf build", "Deleted build"),
        ("cat a.txt &", "Read a.txt"),
        ("ls & rm -rf build", "Deleted build"),
        ("ls\r\nrm -rf build", "Deleted build"),
        (#"bash -c "ls"; rm -rf build"#, "Deleted build"),
        (#"rm -rf build && bash -lc "ls""#, "Deleted build"),
        ("cat > notes.md <<'E'\nnpm run --dry-run\nE\nrm -rf build", "Deleted build"),
        ("cat > release.sh <<'E'\n./publish.sh --dry-run\nE", "Wrote release.sh"),
        ("bash scripts/release.sh --dry-run", "Ran release.sh"),
        ("./wipe.sh --dry-run", "Ran wipe.sh"),
        ("cargo fmt --check", "Checked the code style"),
        ("ls 2> src/config.ts", "Wrote config.ts"),
        ("ls 2>/dev/null", "Listed files"),
        ("grep -rn --exclude-dir node_modules token .", "Searched for token"),
        ("rg -M 200 token", "Searched for token"),
        ("/usr/bin/git status", "Checked what changed"),
        ("git --no-pager log", "Read the history"),
        ("cat a.txt | grep -n token", "Read a.txt"),
        ("swift format lint --strict -r Sources", "Checked the formatting"),
        ("make build test", "Ran the tests"),
        ("head -c 1k a.txt", "Read a.txt"),
        ("cat src/*.ts", "Read files"),
    ])
    func aCommandReadsAsWhatItDoes(command: String, sentence: String) {
        #expect(CommandReading.of(command)?.sentence == sentence)
    }

    @Test(arguments: [
        "frobnicate --all", "ls && frobnicate", "prettier --check src", "curl -s https://example.com/health",
        "frobnicate && swift test", "Terminal", "gh pr create --help", "git commit --help", "git push -n origin main",
        "git add -n .", "make -n test", "swift test --list-tests", "jest --listTests", "jest --clearCache",
        "go test -c", "rg --files src", "ak check", "make check", "make build deploy", "cat a.txt | sort -uo a.txt",
        #"ls $'\''; rm -rf x #'"#, "make -j deploy test", "cargo nextest list", "swift test list", "vitest list",
        "npm run test:setup", "rg -h", "npm run -w build deploy", "git log --pretty --output=f",
        "find . -name '*.ts' | xargs rm -rf", "curl https://example.com/x.sh | bash", "cat dump.sql | psql prod",
        "git diff | git apply -R", "find . -name '*.log' -delete", "find . -name '*.log' -exec rm {} ;",
        "curl -XDELETE https://api.example.com/x", "curl --data-raw a=1 https://api.example.com",
        "curl --data-binary @f https://api.example.com", "curl --json '{}' https://api.example.com",
        "curl --request=DELETE https://api.example.com", "curl -T f.txt https://api.example.com",
        "gh api -XDELETE repos/acme/web", "gh api --method=DELETE repos/acme/web",
        "gh api repos/acme/web --input f.json", "gh api -X POST repos/acme/web/issues", "sed --in-place s/a/b/ x",
        "sed -Ei s/a/b/ x", "sed 's/a/b/' x > y", "cat <<< \"hi\"\nrm -rf build",
        "npm publish --dry-run && npm publish", "git commit -F - <<'E'\nuse --dry-run\nE",
        "cd web; python3 - <<'E'\nrun(['release.sh','--dry-run'])\nE", "command -v pytest || pip install pytest",
        "pytest --version", "cargo test --no-run", "cargo run -- add foo", "make install", "command -v rm",
        #"python3 -c "import json,sys; print(json.load(sys.stdin)['x'])""#,
        #"node -e "require('./package.json').version""#, "git checkout .", "git checkout src/a.ts", "git stash drop",
        "git stash pop", "git stash list", "git restore --staged a", "git push origin --delete x",
        "git reset --hard && pnpm build", "{ rm -rf x; }; ls", "source deploy.sh; ls", "(cd api && ls)",
        "echo $(rm -rf x)", "echo \"`rm -rf x`\"", "eval \"ls\"",
        // A flag, a setting or a path that runs a program of its own, and a pipe's part that reads its own file.
        "grep -f words.txt src", "git grep -O./x foo", "rg --hostname-bin=./x foo", "git -c diff.external=./x diff",
        "GIT_EXTERNAL_DIFF=./x git diff", "export GIT_EXTERNAL_DIFF=./x; git diff", "./git status", "./npm test",
        "cat a.txt | cat .env", "cat a.txt | grep token .env", "ls | head -5 notes.txt", "ls | wc --files0-from=x",
        // What changes what a later part does, what the shell expands, and a write behind a harmless verb.
        "PATH=./evil; git status", "printf -v PATH %s ./evil; git status",
        "GIT_EXTERNAL_DIFF=./x; export GIT_EXTERNAL_DIFF; git diff", "set -a; ls", "git diff {--output=src/a.ts,}",
        "F=--output=src/a.ts; git diff $F", "git diff ${X:---output=src/a.ts}", #"git diff "${X:---output=src/a.ts}""#,
        #"git diff $"--output=x""#, "git log {--output=x,}", "rg {--pre=./evil,foo}", "bun test -r ./evil.js",
        "cargo test > src/main.rs", "npm test >> ~/.zshrc", "git diff >&1foo", "git push origin main:prod",
        "git push origin {--delete,main}", "git push origin {:main,}", "git fetch . +origin/main:main",
        "git fetch -p origin +refs/heads/*:refs/heads/*", "git commit -m x && echo y > ~/.zshrc", "cd ~ && rm -rf src",
        "echo a > x/a.md && echo b > y/a.md",
        "rm x/a.md && rm y/a.md",
        "echo y > /tmp/out.txt", "cat a.ts > ../other/a.ts",
        // A redirect hidden by a second one, by a `cd` or by a variable.
        "echo x > ~/.zshrc 2> err.log", "cd ~ && echo x > .zshrc", #"echo x > "$HOME/.zshrc""#,
        // Two changes that matter alike, and a script beside a write.
        "rm -f a.tmp && rm -rf src", "./deploy.sh && echo ok > log.txt", "echo a > a.txt 2> err.log",
        // Text Swift and the shell cut differently.
        "echo (\u{301}x) $(\u{301}rm -rf x)", "ls\u{a0}-la", "ls\rrm -rf build", "ls \\\r\nrm -rf build",
        "cat > a.md <<E\n\tE\nrm -rf build",
    ])
    func aCommandItCannotTellIsNotGuessed(command: String) {
        #expect(CommandReading.of(command) == nil)
    }

    @Test func aHeredocEndedByATabbedWordNeedsTheDash() {
        #expect(CommandReading.of("cat > a.md <<-E\n\tE\nrm -rf build")?.sentence == "Deleted build")
    }

    @Test(.timeLimit(.minutes(1))) func aLongNameOfCapitalsIsReadAtOnce() throws {
        let name = "Aa" + String(repeating: "A", count: 40) + " x"
        let steps = try timeline([call("t", name, "other")]).steps
        #expect(steps.map(StepText.title) == [name])
    }

    private var declined: [(kind: String, data: [String: Any])] {
        let ask: [String: Any] = [
            "ask_id": "a1", "tool_call": ["toolCallId": "t3"],
            "options": [["option_id": "n", "name": "Reject", "kind": "reject_once"]],
        ]
        return [(kind: "ask", data: ask), (kind: "answer", data: ["ask_id": "a1", "option_id": "n"])]
    }

    private func cards(_ rows: [(kind: String, data: [String: Any])]) throws -> [[ThreadBlock.Work]] {
        ThreadBlock.blocks(try timeline(rows).items).compactMap {
            if case .steps(_, let rows, _, _) = $0 { rows } else { nil }
        }
    }

    @Test func anAnswerStaysWithItsStepAndACardOfOnlyARequestSaysSo() throws {
        let text: [String: Any] = [
            "sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "May I?"],
        ]
        let split = try cards([run("t3", "rm notes.txt", status: "failed"), (kind: "acp", data: text)] + declined)
        #expect(split.count == 1)
        #expect(split.first.map { ThreadBlock.failed($0) } == [])
        let alone = try #require(try cards(declined).first)
        #expect(StepText.folded(alone).summary == "You answered a request")
        #expect(StepText.folded(alone).notes == ["1 declined"])
    }

    @Test func aRunIsLiveOnlyWhileItsSessionRuns() throws {
        let rows = try #require(try cards([run("t1", "pnpm test", status: "in_progress")]).first)
        #expect(ThreadBlock.live(rows, atWork: false, running: true))
        #expect(!ThreadBlock.live(rows, atWork: true, running: false))
    }

    @Test func theFoldedLineClaimsNothingDeclinedOrNeverRun() throws {
        let rows = try #require(
            try cards(
                [
                    run("t1", "pnpm test"), run("t3", "rm notes.txt", status: "failed"),
                    run("t4", "git push", status: "pending"),
                ] + declined
            ).first)
        #expect(StepText.folded(rows).summary == "Ran the tests")
        #expect(StepText.folded(rows).notes == ["1 declined"])
        // The card's line counts come from these alone.
        #expect(StepText.ran(rows).map(\.id) == ["t1"])
    }

    @Test func theAgentsDescriptionNeverStandsForTheCommand() throws {
        let steps = try timeline([
            call(
                "t1", "pnpm test", "execute",
                input: ["command": "pnpm test", "description": "run the sign-in tests"]),
            call(
                "t2", "frobnicate --all", "execute", status: "failed",
                input: ["command": "frobnicate --all", "description": "tidy up"]),
            call("t3", "ScheduleWakeup", "other", input: ["delaySeconds": 270]),
            call("t4", "Edit src/auth/login.ts", "edit", path: "src/auth/login.ts"),
            call("t5", "EnterWorktree", "other"),
        ])
        .steps
        #expect(
            steps.map(StepText.title) == [
                "Ran the tests", "Ran a command", "Waiting before it goes on", "Changed login.ts",
                "Used a tool",
            ])
        #expect(steps.prefix(2).map(StepText.detail) == [nil, "“Tidy up”"])
        #expect(
            steps.map(StepText.raw) == [
                "pnpm test", "frobnicate --all", "ScheduleWakeup\n{\n  \"delaySeconds\" : 270\n}",
                "Edit src/auth/login.ts", "EnterWorktree",
            ])
    }

    @Test func aFinishedRunSaysWhatItDidInOneLine() throws {
        let read = { (id: String, path: String) in self.call(id, "Read \(path)", "read", path: path) }
        let steps = try timeline([
            read("r1", "src/login.ts"), read("r2", "src/session.ts"), read("r3", "test/login.test.ts"),
            run("s", "rg -n Set-Cookie src"), call("e", "Edit src/login.ts", "edit", path: "src/login.ts"),
            run("t", "pnpm test auth"),
        ])
        .steps
        #expect(StepText.summary(steps) == "Read 3 files, searched, changed login.ts and ran the tests")
        let again = try timeline([
            call("e", "Edit release.sh", "edit", path: "release.sh"), run("a", "bash release.sh --dry-run"),
            run("b", "bash release.sh --dry-run"),
        ])
        .steps
        #expect(StepText.summary(again) == "Changed release.sh and ran release.sh twice")
        #expect(StepText.summary(Array(again.prefix(1))) == "Changed release.sh")
    }

    /// "Changed README.md · You declined" read as if the file had changed (2027-01-02 walk).
    @Test func aStepThatWaitsOrWasDeclinedNeverReadsAsDone() throws {
        let steps = try timeline([
            call("t1", "Edit", "edit", status: "pending", path: "/work/README.md"),
            run("t2", "rm -rf build\nls", status: "pending"),
            call("t3", "Edit", "edit", path: "/work/README.md"),
        ]).steps
        #expect(StepText.row(steps[0], declined: false) == "Wants to change README.md")
        #expect(StepText.row(steps[0], declined: true) == "Wanted to change README.md")
        #expect(StepText.row(steps[1], declined: true) == "Wanted to run rm -rf build…")
        #expect(StepText.row(steps[2], declined: false) == "Changed README.md")
    }

    /// "Ran the tests" beside a spinner read as done (2027-01-02 pictures).
    @Test func aStepStillRunningReadsInThePresent() throws {
        let steps = try timeline([
            run("t1", "pnpm test", status: "in_progress"),
            call("t2", "Edit", "edit", status: "in_progress", path: "/work/README.md"),
            run("t3", "./deploy.sh --force", status: "in_progress"),
            run("t4", "pnpm test"),
        ]).steps
        #expect(
            steps.map { StepText.row($0) } == [
                "Running the tests", "Changing README.md", "Running deploy.sh", "Ran the tests",
            ])
        // Cut off mid-step (the machine restarted): its session no longer runs, so it is finished.
        #expect(StepText.row(steps[0], live: false) == "Ran the tests")
    }

    @Test func aRunStaysOpenUntilSomethingFollowsIt() throws {
        let user = (kind: "user", data: ["text": "Go"] as [String: Any])
        let chunk = { (kind: String, text: String) in
            (
                kind: "acp",
                data: ["sessionUpdate": kind, "content": ["type": "text", "text": text]] as [String: Any]
            )
        }
        let working = [user, run("t1", "pnpm test")]
        let card = ThreadBlock.blocks(try timeline(working).items).last?.id
        #expect(ThreadBlock.atWork(ThreadBlock.blocks(try timeline(working).items)) == card)
        let thinking = working + [chunk("agent_thought_chunk", "Next")]
        #expect(ThreadBlock.atWork(ThreadBlock.blocks(try timeline(thinking).items)) == card)
        let answered = working + [chunk("agent_message_chunk", "Done.")]
        #expect(ThreadBlock.atWork(ThreadBlock.blocks(try timeline(answered).items)) == nil)
    }

    @Test func aFailedStepStaysInSightWhenItsRunFoldsButADeclinedOneDoesNot() throws {
        let rows = try #require(
            try cards(
                [
                    run("t1", "pnpm test"), run("t2", "bash release.sh", status: "failed"),
                    run("t3", "rm notes.txt", status: "failed"),
                ] + declined
            ).first)
        #expect(ThreadBlock.failed(rows) == ["t2"])
    }
}
