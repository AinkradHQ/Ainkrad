import AinkradKit
import Foundation
import OpenAPIRuntime
import Testing

@testable import AinkradMac

@MainActor
struct LauncherTests: BrainFixtures {
    private func entries(_ titles: [String]) -> [LauncherEntry] {
        titles.map { LauncherEntry(id: $0, title: $0, symbol: "square", group: .goTo, target: .route(.home)) }
    }

    // Cases ported from the old app's ShellTests.
    @Test func initialsAndScatteredLettersFind() {
        let all = entries(["Terminals", "New agent session", "Citadel Board", "Settings"])
        #expect(Launcher.rank(all, query: "trm").first?.entry.id == "Terminals")
        #expect(Launcher.rank(all, query: "ns").first?.entry.id == "New agent session")
        #expect(Launcher.rank(all, query: "cit bo").first?.entry.id == "Citadel Board")
        #expect(Launcher.rank(all, query: "zzz").isEmpty)
    }

    @Test func emptyQueryKeepsGroupOrder() {
        let shell = ShellModel()
        shell.projects = [ShellItem(id: "p", title: "Harbor", detail: "example/harbor")]
        shell.running = [ShellItem(id: "s", title: "Fix the login", detail: "Harbor · claude")]
        shell.hosts = [ShellItem(id: "h", title: "db-primary", detail: "ubuntu@10.0.4.12")]
        let groups = Launcher.rank(Launcher.entries(shell), query: "").map(\.entry.group)
        #expect(groups == groups.sorted())
        // Terminals and memories are only found by name, once something is typed.
        #expect(Set(groups) == Set(LauncherEntry.Group.allCases).subtracting([.terminals, .brain]))
    }

    @Test func launcherGoesToEveryScreen() {
        let rows = Launcher.rank(Launcher.entries(ShellModel()), query: "")
        let routes = rows.compactMap { row -> Route? in
            if row.entry.group == .goTo, case .route(let r) = row.entry.target { return r }
            return nil
        }
        #expect(routes == Route.allCases)
    }

    /// A session whose agent waits for permission to run `command`.
    private func asking(_ id: String, _ title: String, command: String) throws -> Session {
        Session(
            id: id, projectId: "p1", runnerId: "r", agent: "claude", title: title, state: .asking, branch: nil,
            branches: [], mode: nil,
            pendingAsk: .init(
                askId: "ask-\(id)",
                toolCall: try OpenAPIObjectContainer(unvalidatedValue: ["kind": "execute", "title": command]),
                options: []),
            usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
            updatedAt: now)
    }

    @Test func doHoldsTheActions() throws {
        let shell = ShellModel()
        let stores = CoreStores()
        stores.sessions.upsert(try asking("a", "Lumen", command: "npm install"))
        // Only a permission request is allowed from here: a blocked session has nothing to allow.
        shell.asks = [
            ShellItem(id: "a", title: "Wants to run npm install", detail: "Lumen", answerable: true),
            ShellItem(id: "b", title: "Blocked: its account is at its limit", detail: "Lumen"),
        ]
        let titles = Launcher.entries(shell, stores: stores).filter { $0.group == .act }.map(\.title)
        let commands = ShellShortcut.allCases.filter { $0.route == nil && $0 != .goTo }.map(\.title)
        #expect(titles == commands, "nothing is allowed until it is asked for")
        let asked = Launcher.entries(shell, stores: stores, query: "allow").filter { $0.group == .act }
        #expect(asked.prefix(2).map(\.title) == ["Allow once: Lumen", "Deny: Lumen"])
        #expect(asked.first?.ask == "Wants to run npm install")
        #expect(asked.first?.target == .answer(session: "a", ask: "ask-a", allow: true))
    }

    @Test func aWaitingCommandIsAnsweredOnlyByAWholeVerbOrTheSessionsFullName() {
        let name = "Fix the new API port and all the tests"
        for query in ["allow", "deny", "approve", "allow once", "allow port", "deny api", name.lowercased()] {
            #expect(Launcher.asks(query, for: name), "\(query)")
        }
        for query in ["", "a", "all", "api", "the", "port", "new", "fix", "allo", "allow monorepo", "once"] {
            #expect(!Launcher.asks(query, for: name), "\(query)")
        }
    }

    @Test func anAnswerRowIsFirstOnlyAfterAWholeVerb() throws {
        let shell = ShellModel()
        let stores = CoreStores()
        stores.sessions.upsert(try asking("a", "All the ports", command: "rm -rf build"))
        shell.asks = [ShellItem(id: "a", title: "Wants to run rm -rf build", detail: "Lumen", answerable: true)]
        let first = { (query: String) in
            Launcher.rank(Launcher.entries(shell, stores: stores, query: query), query: query).first?.entry.answers
        }
        #expect(first("all") == false)
        #expect(first("all the ports") == false)
        #expect(first("allow") == true)
    }

    @Test func aLongMemoryIsNotFoundByInitialsOrScatteredLetters() {
        let stores = CoreStores()
        stores.memories.upsert(
            memory(
                "m1", .rule,
                "Prefer our release train over hotfixes. A fix waits for the next cut unless the build is broken for "
                    + "everyone, and then it goes out with a note that says what broke and who was told."))
        stores.sessions.upsert(
            Session(
                id: "s1", projectId: "p1", runnerId: "m1", agent: "claude", title: "Control-plane test DB port",
                state: .ended, branch: nil, branches: [], mode: nil, pendingAsk: nil,
                usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
                updatedAt: now))
        let rows = Launcher.rank(Launcher.entries(ShellModel(), stores: stores, query: "port"), query: "port")
        #expect(rows.first { $0.id != "lore.search" }?.entry.target == .action(.openSession(id: "s1")))
        #expect(!rows.contains { $0.entry.target == .memory("m1", project: nil) })
    }

    @Test func scatteredLettersShowOnlyWhenNothingElseFits() {
        let all = entries(["Port forwarding", "Pick our tests"])
        #expect(Launcher.rank(all, query: "port").map(\.id) == ["Port forwarding"])
        #expect(Launcher.rank(all, query: "pkt").map(\.id) == ["Pick our tests"])
        let real = Launcher.rank(Launcher.entries(ShellModel(), query: "trm"), query: "trm")
        #expect(real.contains { $0.entry.target == .route(.terminals) }, "the note search row isn't a fit")
    }

    @Test func typingFindsFinishedSessionsNotesMemoriesTerminalsAndReposByName() {
        let stores = CoreStores()
        stores.sessions.upsert(
            Session(
                id: "s1", projectId: "p1", runnerId: "m1", agent: "claude", title: "Harbor monorepo move",
                state: .ended, branch: nil, branches: [], mode: nil, pendingAsk: nil,
                usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
                updatedAt: now))
        stores.notes.upsert(
            NoteSummary(
                id: "n1", folderId: nil, title: "Harbor monorepo: decisions", preview: "", pinned: false, version: 1,
                wordCount: 2, linkedCount: 0, updatedBy: nil, createdAt: now, updatedAt: now))
        stores.memories.upsert(memory("m1", .rule, "Harbor builds run in the container."))
        stores.terminals.upsert(terminal("harbor shell", age: 10))
        stores.projects.upsert(
            Project(
                id: "p1", name: "Orbit", repoUrl: "https://github.com/example/harbor-web.git", defaultBranch: "main",
                createdAt: now, updatedAt: now))
        let found = { (query: String) in
            Launcher.rank(Launcher.entries(ShellModel(), stores: stores, query: query), query: query)
                .map(\.entry.target)
        }
        let all = found("harbor")
        #expect(all.contains(.action(.openSession(id: "s1"))))
        #expect(all.contains(.action(.lore(.open("n1")))))
        #expect(all.contains(.memory("m1", project: nil)))
        #expect(all.contains(.terminal("harbor shell")))
        #expect(all.contains(.project("p1")))
        #expect(found("monorepo decisions").contains(.action(.lore(.open("n1")))))
    }

    /// What the bell and the launcher answer in place: a permission, with all of its command. A plan is read first.
    @Test func onlyAPermissionIsAnsweredInPlace() throws {
        let at = Date(timeIntervalSince1970: 1_797_087_600)
        let long = "cd packages/app && pnpm install --frozen-lockfile && pnpm test --filter onboarding"
        var command = Session(
            id: "a", projectId: "p1", runnerId: "r", agent: "claude", title: "Task", state: .asking, branch: nil,
            branches: [], mode: nil,
            pendingAsk: .init(
                askId: "ask-1",
                toolCall: try OpenAPIObjectContainer(unvalidatedValue: ["kind": "execute", "title": long]),
                options: [
                    .init(optionId: "yes", name: "Allow", kind: "allow_once"),
                    .init(optionId: "no", name: "Deny", kind: "reject_once"),
                ]),
            usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: at, updatedAt: at)
        #expect(command.answersInPlace)
        #expect(command.askInFull == "Wants to run \(long)")
        #expect(command.askSummary?.hasSuffix("…") == true)
        command.pendingAsk?.toolCall = try OpenAPIObjectContainer(unvalidatedValue: ["kind": "switch_mode"])
        #expect(!command.answersInPlace)
        command.pendingAsk = nil
        command.state = .interrupted
        #expect(!command.answersInPlace)
    }

    @Test func bestHitLeadsAndItsGroupComesFirst() {
        let shell = ShellModel()
        shell.projects = [ShellItem(id: "p", title: "Machinery", detail: "example/machinery")]
        let rows = Launcher.rank(Launcher.entries(shell), query: "machines")
        #expect(rows.first?.entry.target == .route(.machines))
        let new = Launcher.rank(Launcher.entries(shell), query: "new ai")
        #expect(new.first?.entry.title == "New AI Session")
    }

    @Test func keywordsFindWithLessWeight() {
        let rows = Launcher.rank(Launcher.entries(ShellModel()), query: "runner")
        #expect(rows.first?.entry.target == .command(.addMachine))
    }
}
