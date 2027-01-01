import AinkradKit
import Foundation
import OpenAPIRuntime
import Testing

@testable import AinkradMac

@MainActor
struct LauncherTests {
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
        #expect(Set(groups) == Set(LauncherEntry.Group.allCases))
    }

    @Test func launcherGoesToEveryScreen() {
        let rows = Launcher.rank(Launcher.entries(ShellModel()), query: "")
        let routes = rows.compactMap { row -> Route? in
            if row.entry.group == .goTo, case .route(let r) = row.entry.target { return r }
            return nil
        }
        #expect(routes == Route.allCases)
    }

    @Test func doHoldsTheActions() {
        let shell = ShellModel()
        // Only a permission request is allowed from here: a blocked session has nothing to allow.
        shell.asks = [
            ShellItem(id: "a", title: "Run npm install", detail: "Lumen", answerable: true),
            ShellItem(id: "b", title: "Blocked: its account is at its limit", detail: "Lumen"),
        ]
        let titles = Launcher.entries(shell).filter { $0.group == .act }.map(\.title)
        #expect(titles.first == "Allow once: Run npm install")
        let commands = ShellShortcut.allCases.filter { $0.route == nil && $0 != .goTo }.map(\.title)
        #expect(Array(titles.dropFirst()) == commands)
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
