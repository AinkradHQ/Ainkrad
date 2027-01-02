import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Made-up decisions, as Core sends them.
@MainActor
protocol DecisionFixtures: TerminalFixtures {}

extension DecisionFixtures {
    typealias Candidate = Components.Schemas.DecisionCandidate

    var machines: [Candidate] {
        [
            Candidate(
                id: "m1", label: "build-box",
                scores: [
                    .init(name: "has_memory", value: 1), .init(name: "free_slots", value: 3),
                    .init(name: "ran_project", value: 1),
                ]),
            Candidate(
                id: "m2", label: "studio-mac",
                scores: [
                    .init(name: "has_memory", value: 0), .init(name: "free_slots", value: 1),
                    .init(name: "ran_project", value: 1),
                ]),
            Candidate(id: "m3", label: "lab-pi", rejected: "It is offline"),
        ]
    }

    var accounts: [Candidate] {
        [
            Candidate(id: "a1", label: "work@example.com", scores: [.init(name: "priority", value: -1)]),
            Candidate(id: "a2", label: "team@example.com", scores: [.init(name: "priority", value: -2)]),
            Candidate(id: "a3", label: "personal@example.com", rejected: "At its usage limit until 14:20"),
        ]
    }

    func decision(
        _ id: String, kind: String = DecisionWords.machine, subject: String? = "s1", minutesAgo: Double = 5,
        level: Components.Schemas.DecisionLevel = .suggest, decider: String = "rules", chosen: String? = "m1",
        blocked: String? = nil, pick: String? = "m1", asked: Components.Schemas.DecisionAsk? = nil, open: Bool = false,
        answer: String? = nil, right: Bool? = nil
    ) -> CoreDecision {
        CoreDecision(
            id: id, at: now.addingTimeInterval(-minutesAgo * 60), kind: kind, subject: subject, level: level,
            decider: decider, chosen: chosen, blocked: blocked,
            candidates: kind == DecisionWords.machine ? machines : accounts, pick: pick, asked: asked, open: open,
            answer: answer, right: right)
    }

    func kind(
        _ id: String, _ title: String, level: Components.Schemas.DecisionLevel, checked: Int, right: Int, atLeast: Int,
        back: DecisionKind.BackPayload? = nil
    ) -> DecisionKind {
        DecisionKind(
            id: id, title: title, level: level,
            evidence: .init(
                checked: checked, right: right, atLeast: atLeast, blind: checked, spot: 0, needed: 59, target: 95,
                ready: checked >= 59 && atLeast >= 95),
            spotIn: 10, back: back)
    }

    /// Stores with three sessions on two machines, and the two kinds.
    func stores(decisions: [CoreDecision]) -> CoreStores {
        let stores = CoreStores()
        stores.projects.load([
            Project(id: "p", name: "Northwind Atlas", repoUrl: nil, defaultBranch: nil, createdAt: now, updatedAt: now)
        ])
        stores.runners.load([
            Runner(
                id: "m1", name: "build-box", platform: "linux-x64", online: true, agents: [], version: "1",
                lastSeenAt: now)
        ])
        stores.sessions.load(
            [("s1", "Refactor the importer"), ("s2", "Fix the login redirect"), ("s3", "Update the changelog")].map {
                Session(
                    id: $0.0, projectId: "p", runnerId: "m1", agent: "claude", title: $0.1, state: .starting,
                    branch: "b", branches: [], mode: nil, pendingAsk: nil,
                    usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: now,
                    updatedAt: now)
            })
        stores.decisions.load(decisions)
        stores.decisionKinds.load([
            kind(
                DecisionWords.machine, "Which machine an AI Session runs on", level: .act, checked: 88, right: 88,
                atLeast: 96),
            kind(
                DecisionWords.account, "Which account an AI Session uses", level: .suggest, checked: 61, right: 61,
                atLeast: 95),
        ])
        return stores
    }

    /// The folder pictures are written to, when asked for.
    nonisolated static var shots: String? { ProcessInfo.processInfo.environment["AINKRAD_SHOTS"] }

    /// Draws `view` over `model` in a window off the screen, and writes the picture when `AINKRAD_SHOTS` is set.
    func draw(
        _ view: some View, _ model: DecisionsModel, _ name: String, width: CGFloat, night: Bool
    ) async throws {
        // Over the wallpaper, as in the app: glass over nothing draws as a blank slab.
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            view
        }
        .environment(model)
        .environment(ShellModel(defaults: Scratch().defaults))
        .coreTheme()
        .frame(width: width, height: 900)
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
        guard let folder = Self.shots, let png = try await WindowShot.png(host) else { return }
        try png.write(
            to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(Int(width))-\(night ? "night" : "day").png"))
    }
}

@MainActor
struct DecisionWordsTests: DecisionFixtures {
    @Test func aRulesChoiceSaysWhatDecidedIt() {
        let made = decision("d1")
        #expect(DecisionWords.why(made) == "Most free slots, and it ran this project before.")
        #expect(DecisionWords.stage(made) == .scoring)
        #expect(DecisionWords.notes(made)[0] == "3 options, 1 ruled out")
        #expect(String(DecisionWords.line(made, subject: "Fix it").characters) == "Ran Fix it on build-box")
        #expect(DecisionWords.note(machines[0], kind: made.kind) == "3 free slots · ran this project")
        #expect(DecisionWords.note(machines[1], kind: made.kind) == "short of memory · 1 free slot · ran this project")
        #expect(DecisionWords.note(accounts[1], kind: DecisionWords.account) == "Number 2 in your order")
        #expect(DecisionWords.note(machines[2], kind: made.kind) == "It is offline")
    }

    @Test func aChoiceThePersonMadeIsTheirs() {
        let asked = decision("d1", decider: "human", chosen: "m2")
        #expect(DecisionWords.stage(asked) == .you)
        #expect(DecisionWords.why(asked) == "You asked for it. Ainkrad would have picked build-box.")
        #expect(DecisionWords.notes(asked)[3] == "You asked for studio-mac")
        let same = decision("d2", decider: "human")
        #expect(DecisionWords.why(same) == "You asked for it. Ainkrad would have picked the same.")
    }

    @Test func aShownPickComesFirstAndABlindOneKeepsItsPlace() {
        let shown = decision("d1", chosen: "m2", pick: "m2", asked: .suggest, open: true)
        #expect(DecisionWords.options(of: shown).map(\.id) == ["m2", "m1"])
        let blind = decision("d2", chosen: "m2", pick: "m2", asked: .blind, open: true)
        #expect(DecisionWords.options(of: blind).map(\.id) == ["m1", "m2"])
        #expect(DecisionWords.stage(blind) == .you)
        #expect(DecisionWords.question(shown, subject: "X") == "Which machine should “X” run on?")
        let spot = decision("d3", kind: DecisionWords.account, chosen: "a1", pick: "a1", asked: .spot, open: true)
        #expect(DecisionWords.question(spot, subject: "X") == "Which account would you have picked for “X”?")
        #expect(DecisionWords.stage(spot) == .scoring)
    }

    @Test func nothingToChooseIsTheRulesWord() {
        let blocked = decision("d1", chosen: nil, blocked: "No machine is online.", pick: nil)
        #expect(DecisionWords.why(blocked) == "No machine is online.")
        #expect(DecisionWords.stage(blocked) == .rules)
        #expect(String(DecisionWords.line(blocked, subject: "X").characters) == "Couldn’t choose for X")
    }

    @Test func aLessonSaysItsReasonAndWhatItChanges() {
        func lesson(why: String? = nil, replaces: String? = nil, insteadOf: String? = nil) -> BrainSuggestion {
            BrainSuggestion(
                id: "g1", at: now, kind: .rule, body: "Indent with tabs.", why: why, signal: .correction,
                state: .waiting, replaces: replaces, insteadOf: insteadOf)
        }
        #expect(DecisionWords.detail(of: lesson()) == nil)
        let replacing = lesson(why: "Diffs stay small.", replaces: "Indent with spaces.")
        #expect(DecisionWords.detail(of: replacing) == "Why: Diffs stay small.\nReplaces “Indent with spaces.”")
        let here = DecisionWords.detail(of: lesson(insteadOf: "Indent with spaces."))
        #expect(here == "Here, in place of “Indent with spaces.”, which every other project is still told")
    }

    @Test func aLessonSavedAloneIsAskedAboutAfterTheFact() {
        func lesson(asked: Components.Schemas.DecisionAsk? = nil, open: Bool = false, answer: String? = nil)
            -> CoreDecision
        {
            decision(
                "d1", kind: DecisionWords.keep, subject: "g1", level: .act, chosen: "keep", pick: "keep", asked: asked,
                open: open, answer: answer, right: answer.map { $0 == "keep" })
        }
        let spot = lesson(asked: .spot, open: true)
        #expect(
            DecisionWords.question(spot, subject: "Indent with tabs.")
                == "Ainkrad kept “Indent with tabs” by itself. Keep it?")
        #expect(DecisionWords.unshown(spot) == "It is saved already. Skip takes it back, unless you changed it since.")
        let back = lesson(asked: .spot, answer: "skip")
        #expect(String(DecisionWords.line(back, subject: "X").characters) == "You said no to X")
        #expect(DecisionWords.why(back) == "You said no. It isn’t proposed again.")
        #expect(String(DecisionWords.line(lesson(asked: .spot, answer: "keep"), subject: "X").characters) == "Kept X")
        #expect(DecisionWords.why(lesson()) == "It reads as an instruction that lasts, in your words alone.")
    }

    @Test func evidenceIsSaidAsABoundNeverABarePercent() {
        let few = kind("k", "t", level: .watch, checked: 12, right: 10, atLeast: 56).evidence
        #expect(DecisionWords.headline(few) == "10 of 12 right so far")
        #expect(DecisionWords.progress(few) == "12 of 59 checked")
        let ready = kind("k", "t", level: .suggest, checked: 61, right: 61, atLeast: 95)
        #expect(DecisionWords.headline(ready.evidence) == "At least 95% right")
        #expect(DecisionWords.progress(ready.evidence) == "61 checked")
        #expect(
            DecisionWords.notReady(kind("k", "t", level: .watch, checked: 58, right: 58, atLeast: 94))
                == "1 more checked decision before it can act.")
        #expect(
            DecisionWords.notReady(kind("k", "t", level: .suggest, checked: 70, right: 66, atLeast: 87))
                == "It can act once it is at least 95% right. Now: at least 87%.")
    }

    @Test func whatIsMissingComesWithHowLongItTakesAtThePersonsPace() {
        let machine = kind(DecisionWords.machine, "t", level: .suggest, checked: 6, right: 6, atLeast: 60)
        // Seven checked in the last two weeks; one older, one of another kind and one unchecked don't count.
        let recent = (1...7).map { decision("d\($0)", minutesAgo: Double($0) * 1440, right: true) }
        let others = [
            decision("old", minutesAgo: 20 * 1440, right: true),
            decision("acct", kind: DecisionWords.account, right: false), decision("open", open: true),
        ]
        let pace = DecisionWords.pace(of: machine, in: recent + others, now: now)
        #expect(pace == 0.5)
        #expect(
            DecisionWords.notReady(machine, pace: pace)
                == "53 more checked decisions before it can act: about 4 months at your pace.")
        #expect(
            DecisionWords.notReady(machine, pace: 4)
                == "53 more checked decisions before it can act: about 2 weeks at your pace.")
        #expect(
            DecisionWords.notReady(machine, pace: 10)
                == "53 more checked decisions before it can act: about 6 days at your pace.")
        #expect(
            DecisionWords.notReady(machine, pace: 60)
                == "53 more checked decisions before it can act: about a day at your pace.")
        #expect(DecisionWords.notReady(machine) == "53 more checked decisions before it can act.")
    }
}

@MainActor
struct DecisionsModelTests: DecisionFixtures {
    @Test func waitingIsOldestFirstAndRecentLeavesItOut() {
        let model = DecisionsModel(
            stores: stores(decisions: [
                decision("d3", minutesAgo: 1, asked: .blind, open: true),
                decision("d2", subject: "s2", minutesAgo: 9, asked: .suggest, open: true),
                decision("d1", subject: "s3", minutesAgo: 30),
            ])
        ) { nil }
        #expect(model.waiting.map(\.id) == ["d2", "d3"])
        #expect(model.current?.id == "d2")
        model.move(1)
        #expect(model.current?.id == "d3")
        model.move(1)
        #expect(model.current?.id == "d3")
        #expect(model.recent.flatMap(\.decisions).map(\.id) == ["d1"])
        model.query = "changelog"
        #expect(model.recent.flatMap(\.decisions).map(\.id) == ["d1"])
        model.query = "nothing like it"
        #expect(model.recent.isEmpty)
        #expect(model.subject(of: model.waiting[0]) == "Fix the login redirect")
        // A held session's machine is only Ainkrad's pick, which a blind check hides.
        #expect(model.context(of: model.waiting[0]) == "Northwind Atlas · claude")
    }

    @Test func aSessionsOpenRequestIsAnsweredOnlyInItsSession() {
        let request = decision("d1", kind: DecisionWords.permission, asked: .suggest, open: true)
        #expect(DecisionWords.sessionToAnswerIn(request) == "s1")
        // A spot check answers no request: the edit is made.
        let spot = decision("d2", kind: DecisionWords.permission, asked: .spot, open: true)
        #expect(DecisionWords.sessionToAnswerIn(spot) == nil)
        #expect(DecisionWords.sessionToAnswerIn(decision("d3", asked: .suggest, open: true)) == nil)
    }

    @Test func aDecisionThatJustCameIntoViewTakesNoKeyForAMoment() {
        #expect(!Settle.passed(since: now, now: now.addingTimeInterval(0.2)))
        #expect(Settle.passed(since: now, now: now.addingTimeInterval(Settle.time)))
    }

    @Test func actingAsksFirstAndOnlyWithTheEvidence() {
        let model = DecisionsModel(stores: stores(decisions: [])) { nil }
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        let ready = kind(DecisionWords.account, "t", level: .suggest, checked: 61, right: 61, atLeast: 95)
        model.set(.act, for: ready)
        #expect(model.promoting?.id == ready.id)
        model.promoting = nil
        model.set(.act, for: kind(DecisionWords.account, "t", level: .suggest, checked: 41, right: 39, atLeast: 85))
        #expect(model.promoting == nil)
        #expect(toasts == ["18 more checked decisions before it can act."])
    }
}

/// Pictures of Decisions at the widths the mockup was checked at (640, 900, 1400), night and day, in a window off the
/// screen, written as PNGs to the `AINKRAD_SHOTS` folder. Without it the test is skipped.
@MainActor
struct DecisionScreenShotsTests: DecisionFixtures {
    private func model() -> DecisionsModel {
        let moved = DecisionKind.BackPayload(at: now.addingTimeInterval(-8 * 86_400), why: "Its rules changed.")
        let stores = stores(decisions: [
            decision("w1", kind: DecisionWords.account, chosen: "a1", pick: "a1", asked: .suggest, open: true),
            decision("w2", subject: "s2", minutesAgo: 3, asked: .blind, open: true),
            decision("r1", subject: "s2", minutesAgo: 6, level: .act),
            decision(
                "r2", kind: DecisionWords.account, subject: "s3", minutesAgo: 48, chosen: "a2", pick: "a1",
                asked: .suggest, answer: "a2", right: false),
            decision("r3", subject: "s3", minutesAgo: 190, decider: "human", chosen: "m2"),
            decision("r4", minutesAgo: 1600, level: .act, asked: .spot, answer: "m1", right: true),
        ])
        stores.decisionKinds.load(
            stores.decisionKinds.records + [
                kind(
                    "brain.save", "Whether something said is worth keeping", level: .suggest, checked: 41, right: 39,
                    atLeast: 85, back: moved)
            ])
        return DecisionsModel(stores: stores) { nil }
    }

    private func draw(_ model: DecisionsModel, _ name: String, width: CGFloat, night: Bool) async throws {
        try await draw(DecisionsScreen(), model, name, width: width, night: night)
    }

    @Test(.enabled(if: shots != nil)) func theScreenDrawsAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [640, 900, 1400] {
                try await draw(model(), "decisions", width: width, night: night)
            }
            let opened = model()
            opened.opened = "r1"
            opened.evidence = DecisionWords.account
            opened.selection = "w2"
            try await draw(opened, "decisions-opened", width: 1400, night: night)
            let trust = model()
            trust.tab = .trust
            try await draw(trust, "decisions-trust", width: 640, night: night)
            // The sheet by itself: shown as a modal it would hold the app's one Esc owner, which other tests ask.
            let asked = model()
            if let kind = asked.kinds.first(where: { $0.id == DecisionWords.account }) {
                try await draw(PromoteSheet(kind: kind), asked, "decisions-promote", width: 640, night: night)
            }
            // A lesson the Brain saved by itself, put to the person after the fact.
            let keeps = [Candidate(id: "keep", label: "Keep"), Candidate(id: "skip", label: "Skip")]
            let saved = stores(decisions: [
                CoreDecision(
                    id: "k1", at: now.addingTimeInterval(-240), kind: DecisionWords.keep, subject: "g1", level: .act,
                    decider: "rules", chosen: "keep", candidates: keeps, pick: "keep", asked: .spot, open: true)
            ])
            saved.suggestions.load([
                BrainSuggestion(
                    id: "g1", at: now, kind: .rule, body: "Run the linter before every commit.", signal: .remember,
                    state: .kept)
            ])
            for width: CGFloat in [640, 1400] {
                let spot = DecisionsModel(stores: saved) { nil }
                try await draw(spot, "decisions-lesson-spot", width: width, night: night)
            }
            let empty = DecisionsModel(stores: stores(decisions: [])) { nil }
            try await draw(empty, "decisions-empty", width: 1400, night: night)
        }
    }
}
