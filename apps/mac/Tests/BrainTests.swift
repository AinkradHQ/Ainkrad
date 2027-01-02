import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Made-up memories, as Core sends them.
@MainActor
protocol BrainFixtures: TerminalFixtures {}

extension BrainFixtures {
    func memory(
        _ id: String, _ kind: MemoryKind, _ body: String, why: String? = nil, project: String? = nil,
        via: BrainMemory.ViaPayload = .app, source: (String, String)? = nil, given: Int64 = 0, daysAgo: Double = 3,
        history: [String] = [], confirmed: Int64 = 0, changed: String? = nil, insteadOf: String? = nil,
        matched: Int64 = 0, archived: Bool = false
    ) -> BrainMemory {
        let at = now.addingTimeInterval(-daysAgo * 86_400)
        return BrainMemory(
            id: id, kind: kind, body: body, why: why, projectId: project, via: via,
            source: source.map { .init(sessionId: $0.0, sessionTitle: $0.1, seq: 4) }, given: given,
            lastGivenAt: given == 0 ? nil : now.addingTimeInterval(-3600), confirmed: confirmed, matched: matched,
            archivedAt: archived ? now.addingTimeInterval(-1800) : nil,
            recheck: changed.map { .init(file: $0, at: now.addingTimeInterval(-7200)) }, insteadOf: insteadOf,
            createdAt: at, updatedAt: at,
            history: history.isEmpty ? nil : history.map { .init(body: $0, until: at.addingTimeInterval(86_400)) })
    }

    /// Three rules for every project and eight memories of every kind for Harbor app.
    var memories: [BrainMemory] {
        [
            memory(
                "e1", .rule, "Use merge commits; never squash.", why: "The history is read commit by commit.", given: 31
            ),
            memory(
                "e2", .rule, "Never add an attribution line to a commit.", via: .session,
                source: ("s1", "Fix the login redirect"), given: 31),
            memory("e3", .preference, "Answer in short sentences, tables for comparisons.", via: .cli, given: 12),
            memory(
                "h1", .rule, "Run the tests in the container, never on the host.", why: "The host has no database.",
                project: "p1", via: .session, source: ("s1", "Fix the login redirect"), given: 14,
                history: ["Run the tests in Docker."]),
            memory("h2", .rule, "Target the development branch with every pull request.", project: "p1", given: 14),
            memory("h3", .rule, "Never touch the payments module without asking.", project: "p1", via: .cli, given: 9),
            memory("h4", .preference, "Name branches type/short-slug.", project: "p1", given: 14),
            memory(
                "h5", .procedure, "To release: bump the version, tag it, then run the release script.", project: "p1",
                via: .session, source: ("s2", "Ship 2.4"), given: 6),
            memory("h6", .procedure, "To add a migration, use the generator, then review the SQL.", project: "p1"),
            memory(
                "h7", .decision, "Postgres holds the queue; no separate broker.", why: "One thing to back up.",
                project: "p1", given: 14),
            memory("h8", .fact, "Staging is at staging.harbor.example.", project: "p1", given: 14),
        ]
    }

    func stores(memories: [BrainMemory]) -> CoreStores {
        let stores = CoreStores()
        stores.projects.load(
            [("p1", "Harbor app"), ("p2", "Northwind Atlas"), ("p3", "Tide web"), ("p4", "Lantern docs")].map {
                Project(id: $0.0, name: $0.1, repoUrl: nil, defaultBranch: nil, createdAt: now, updatedAt: now)
            })
        stores.memories.load(memories)
        return stores
    }

    func hit(_ seq: Int64, _ origin: RecordHit.OriginPayload, _ snippet: String, marks: [[Int]] = []) -> RecordHit {
        RecordHit(
            sessionId: "s1", sessionTitle: "Fix the login redirect", projectId: "p1", seq: seq,
            at: now.addingTimeInterval(-5 * 86_400), origin: origin, snippet: snippet, ranges: marks)
    }

    var status: Components.Schemas.BrainStatus {
        .init(
            messages: 1840, embedded: 1840, model: "e5-small",
            weeks: [("2027-01-11", 64, 6), ("2027-01-04", 71, 9), ("2026-12-28", 58, 11), ("2026-12-21", 40, 14)]
                .map { .init(week: $0.0, typed: $0.1, repeated: $0.2) })
    }
}

@MainActor
struct BrainWordsTests: BrainFixtures {
    @Test func aMemorySaysWhereItCameFrom() {
        #expect(BrainWords.source(of: memories[0]) == "You added it here")
        #expect(BrainWords.source(of: memories[1]) == "You said it in “Fix the login redirect”")
        #expect(BrainWords.source(of: memories[2]) == "Added with ainkrad brain remember")
        let picked = memory("x", .rule, "Y.", source: ("s2", "Ship 2.4"))
        #expect(BrainWords.source(of: picked) == "You picked it from “Ship 2.4”")
    }

    @Test func useIsCountedInSessions() {
        #expect(BrainWords.use(of: memory("a", .rule, "A.")) == "Not given yet")
        #expect(BrainWords.use(of: memory("a", .rule, "A.", given: 1)) == "Given to 1 session")
        #expect(BrainWords.use(of: memory("a", .rule, "A.", given: 14)) == "Given to 14 sessions")
        // Told to running sessions with a prompt, before any session started with it: that is a use.
        #expect(BrainWords.use(of: memory("a", .rule, "A.", matched: 2)) == "Given to 2 sessions, with a prompt")
        #expect(BrainWords.use(of: memory("a", .rule, "A.", given: 3, matched: 2)) == "Given to 3 sessions")
    }

    @Test func aMemoryInDoubtSaysWhatChangedAndOneStoodBySaysHowOften() {
        let doubted = memory("a", .fact, "Services start from compose.yaml.", changed: "compose.yaml")
        #expect(BrainWords.line(of: doubted) == "Fact · compose.yaml changed \(BrainWords.day(doubted.recheck!.at))")
        #expect(BrainWords.line(of: memory("a", .fact, "A.")).hasPrefix("Fact · You added it here · "))
        #expect(BrainWords.confirmed(doubted) == nil)
        let stoodBy = { BrainWords.confirmed(memory("a", .rule, "A.", confirmed: $0)) }
        #expect(stoodBy(1) == "You said it again or confirmed it once.")
        #expect(stoodBy(3) == "You said it again or confirmed it 3 times.")
    }

    @Test func anArchivedMemorySaysSinceWhenAndAUsedOneHowOften() {
        let archived = memory("a", .fact, "Staging is rebuilt every night.", via: .suggested, given: 30, archived: true)
        #expect(BrainWords.line(of: archived) == "Fact · Not told since \(BrainWords.day(archived.archivedAt!))")
        #expect(archived.standsToConfirm)
        #expect(!memory("a", .fact, "A.").standsToConfirm)
        let used = { BrainWords.matched(memory("a", .rule, "A.", matched: $0)) }
        #expect(used(0) == nil)
        #expect(used(1) == "Brought up with a prompt in 1 session.")
        #expect(used(4) == "Brought up with a prompt in 4 sessions.")
    }

    @Test func aPromptThatOnlyAsksToRememberIsRead() {
        // The same lines Core's own rule is checked with (`brain/remember.rs`).
        let pnpm = BrainWords.remembered("remember: use pnpm here, never npm")
        #expect(pnpm?.everywhere == false && pnpm?.sentence == "use pnpm here, never npm.")
        let short = BrainWords.remembered(" Please remember everywhere this: short answers first! ")
        #expect(short?.everywhere == true && short?.sentence == "short answers first!")
        for task in [
            "remember to run the tests, then fix the login", "remember: what did we decide about the queue?",
            "remember: pnpm", "remember: use pnpm here\n\nnow fix the login redirect",
            "fix the login and remember: use pnpm",
        ] {
            #expect(BrainWords.remembered(task) == nil, "\(task)")
        }
    }

    @Test func kindsHaveThePersonsNames() {
        #expect(
            MemoryKind.allCases.map(BrainWords.plural) == ["Rules", "Preferences", "How-tos", "Decisions", "Facts"])
        #expect(BrainWords.one(.procedure) == "a how-to" && BrainWords.one(nil) == "a memory")
    }

    @Test func theWeekSaysItsCountAndTheOneBefore() {
        let week = BrainWeek(id: "2026-12-28", typed: 58, repeated: 1)
        #expect(WeekIsland.day("2026-12-28").hasPrefix("28 Dec"))
        #expect(
            WeekIsland.words(week, before: nil)
                .hasPrefix("of 58 prompts said again what an earlier AI Session was told, in the week of 28 Dec"))
        #expect(WeekIsland.words(week, before: week).hasSuffix("1 the week before."))
    }
}

@MainActor
struct BrainModelTests: BrainFixtures {
    private func model() -> BrainModel { BrainModel(stores: stores(memories: memories)) { nil } }

    @Test func aPlaceShowsItsOwnMemoriesAndTheTabOneKind() {
        let model = model()
        #expect(model.shown.map(\.id) == ["e1", "e2", "e3"])
        model.show("p1")
        #expect(model.shown.count == 8 && model.placeName == "Harbor app")
        model.kind = .procedure
        #expect(model.shown.map(\.id) == ["h5", "h6"])
        model.show("p2")
        #expect(model.kind == nil && model.shown.isEmpty)
        #expect(model.name(of: "gone") == "a removed project")
    }

    @Test func searchFindsMemoriesInEveryPlaceByEveryWord() {
        let model = model()
        model.show("p2")
        model.query = "tests HOST"
        #expect(model.isSearching && model.found.map(\.id) == ["h1"] && model.visible.map(\.id) == ["h1"])
        model.query = "one thing"
        #expect(model.found.map(\.id) == ["h7"])
        model.query = "  "
        #expect(!model.isSearching)
    }

    @Test func theKeysMoveThroughTheRowsAndStopAtTheEnds() {
        let model = model()
        model.move(1)
        #expect(model.selection == "e1")
        model.move(-1)
        #expect(model.selection == "e1")
        model.move(1)
        model.move(1)
        model.move(1)
        #expect(model.selection == "e3")
        model.toggle("e3")
        #expect(model.opened == "e3")
        model.edit(memories[2])
        #expect(model.opened == nil && model.editing == "e3" && model.draft == memories[2].body)
        model.toggle("e3")
        #expect(model.editing == nil && model.opened == "e3")
    }

    @Test func aLineAlreadySavedIsNotOfferedAgain() {
        let model = model()
        #expect(model.saved(hit(4, .typed, "Run the tests in the container")))
        #expect(!model.saved(hit(9, .typed, "Something else")))
    }

    @Test func whatAToolPrintedComesAfterWhatWasSaid() {
        let hits = [
            hit(12, .tool, "npm ERR! the tests fail"), hit(4, .typed, "the tests fail on the host"),
            hit(20, .file, "tests.md"), hit(6, .agent, "The tests fail because there is no database."),
        ]
        let (said, output) = RecordHit.split(hits)
        #expect(said.map(\.seq) == [4, 6])
        #expect(output.map(\.seq) == [12, 20])
    }

    @Test func theWeeksReadOldestFirst() {
        let model = model()
        #expect(model.weeks.isEmpty)
        model.status = status
        #expect(model.weeks.map(\.repeated) == [14, 11, 9, 6])
    }

    @Test func withNoCoreAChangeSaysSoAndKeepsTheText() async throws {
        let model = model()
        var toasts: [ToastKind] = []
        model.showToast = { toasts.append($0.kind) }
        model.quick = "   "
        model.quickAdd()
        model.edit(memories[0])
        model.draft = memories[0].body
        model.saveEdit()
        try await Task.sleep(for: .milliseconds(50))
        #expect(toasts.isEmpty && model.editing == nil)
        // What Core didn't take is back where it was written: the field, the editor, the sheet.
        model.quick = "Keep it small."
        model.quickAdd()
        #expect(model.quick.isEmpty)
        model.edit(memories[0])
        model.draft = "Said another way."
        model.saveEdit()
        let draft = MemoryDraft(body: "From the sheet.")
        model.adding = draft
        model.confirm(draft)
        #expect(model.editing == nil && model.adding == nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(toasts == [.error, .error, .error] && model.memories.count == 11)
        #expect(model.quick == "Keep it small.")
        #expect(model.editing == memories[0].id && model.draft == "Said another way.")
        #expect(model.adding == draft)
    }
}

@MainActor
struct BrainScreenShotsTests: BrainFixtures {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]

    private func model(_ list: [BrainMemory]? = nil) -> BrainModel {
        let model = BrainModel(stores: stores(memories: list ?? memories)) { nil }
        model.status = status
        model.show("p1")
        return model
    }

    private func draw(_ model: BrainModel, _ name: String, width: CGFloat, night: Bool) async throws {
        try await draw(BrainScreen(), model, name, width: width, night: night)
    }

    private func draw(_ view: some View, _ model: BrainModel, _ name: String, width: CGFloat, night: Bool) async throws
    {
        let root =
            view
            .environment(model)
            .environment(ShellModel(defaults: Scratch().defaults))
            .coreTheme()
            .frame(width: width, height: 900)
            // The app's wallpaper stands behind the screen; glass on nothing can't be judged.
            .background(night ? Color(white: 0.08) : Color(white: 0.86))
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 900), styleMask: [.borderless],
            backing: .buffered, defer: false)
        // Closed by the test, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        window.backgroundColor = night ? .black : .lightGray
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(800))
        guard let folder = Self.folder, let png = try await WindowShot.png(host) else { return }
        try png.write(
            to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(Int(width))-\(night ? "night" : "day").png"))
    }

    @Test(.enabled(if: folder != nil)) func theScreenDrawsAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [640, 900, 1400] {
                try await draw(model(), "brain", width: width, night: night)
            }
            let kind = model()
            kind.kind = .procedure
            try await draw(kind, "brain-kind", width: 1400, night: night)
            let none = model(memories.filter { $0.kind != .decision })
            none.kind = .decision
            try await draw(none, "brain-nokind", width: 900, night: night)
            let opened = model()
            opened.toggle("h1")
            try await draw(opened, "brain-opened", width: 1400, night: night)
            try await draw(opened, "brain-opened", width: 640, night: night)
            // One fact an agent's change put in doubt, selected and opened, and a lesson told in place of a rule.
            let doubt = model(
                memories.map { old in
                    switch old.id {
                    case "h8":
                        memory(
                            "h8", .fact, "Services start from compose.yaml, the database first.", project: "p1",
                            given: 14, confirmed: 2, changed: "compose.yaml")
                    case "h4":
                        memory(
                            "h4", .preference, "Answer in full sentences here.", project: "p1", via: .suggested,
                            source: ("s2", "Ship 2.4"), given: 3,
                            insteadOf: "Answer in short sentences, tables for comparisons.")
                    case "h7":
                        memory(
                            "h7", .decision, "Postgres holds the queue; no separate broker.",
                            why: "One thing to back up.", project: "p1", via: .suggested, source: ("s2", "Ship 2.4"),
                            given: 30, archived: true)
                    case "h2":
                        memory(
                            "h2", .rule, "Target the development branch with every pull request.", project: "p1",
                            given: 14, matched: 4)
                    default: old
                    }
                })
            for width: CGFloat in [640, 900, 1400] {
                try await draw(doubt, "brain-recheck", width: width, night: night)
            }
            doubt.selection = "h8"
            doubt.toggle("h8")
            for width: CGFloat in [640, 1400] {
                try await draw(doubt, "brain-recheck-opened", width: width, night: night)
            }
            doubt.toggle("h4")
            try await draw(doubt, "brain-instead", width: 1400, night: night)
            // One the Brain proposed that no prompt needed, archived, and one prompts brought up.
            doubt.selection = "h7"
            doubt.toggle("h7")
            for width: CGFloat in [640, 1400] {
                try await draw(doubt, "brain-archived", width: width, night: night)
            }
            doubt.toggle("h2")
            try await draw(doubt, "brain-used", width: 1400, night: night)
            let editing = model()
            editing.edit(memories[4])
            try await draw(editing, "brain-edit", width: 1400, night: night)
            let search = model()
            search.query = "tests"
            search.hits = [
                hit(4, .typed, "remember: run the tests in the container, never on the host", marks: [[18, 23]]),
                hit(9, .typed, "the tests fail on the host because it has no database", marks: [[4, 9]]),
                hit(12, .agent, "I ran the tests in the container: 212 passed.", marks: [[10, 15]]),
                hit(13, .tool, "test result: ok. 212 passed; 0 failed", marks: []),
            ]
            for width: CGFloat in [640, 1400] { try await draw(search, "brain-search", width: width, night: night) }
            let words = model()
            words.status?.model = nil
            words.query = "nothing like it"
            try await draw(words, "brain-nohits", width: 1400, night: night)
            let everywhere = model()
            everywhere.show(nil)
            try await draw(everywhere, "brain-everywhere", width: 1400, night: night)
            let empty = model()
            empty.show("p3")
            try await draw(empty, "brain-empty", width: 1400, night: night)
            let first = model([])
            first.status = nil
            first.show(nil)
            try await draw(first, "brain-first", width: 1400, night: night)
            // The sheets by themselves: shown as modals they would hold the app's one Esc owner, which other tests ask.
            let told = ToldPage(
                place: "Harbor app",
                brief: .init(
                    text: """
                        Notes from Ainkrad, kept for the person you are working for. Follow them unless they tell you otherwise.

                        How they want things done, in every project:
                        - Use merge commits; never squash. Why: The history is read commit by commit.
                        - Never add an attribution line to a commit.

                        About this project:
                        - Run the tests in the container, never on the host. Why: The host has no database.
                        - Target the development branch with every pull request.
                        """, memories: 11, leftOut: 0, words: 143, page: 600,
                    rules: "You work in a git worktree that starts detached at origin/main. Before you change files, "
                        + "create a branch for the change with `git switch -c <name>`. Commit on the branch when a "
                        + "piece of work is done, with a Conventional Commits message. Never push and never open "
                        + "pull requests: the person does that from Ainkrad."))
            try await draw(ToldSheet(page: told), model(), "brain-told", width: 900, night: night)
            let draft = MemoryDraft(
                body: "the tests fail on the host because it has no database", project: "p1", source: search.hits[1])
            try await draw(AddMemorySheet(draft: draft), model(), "brain-add", width: 640, night: night)
        }
    }
}
