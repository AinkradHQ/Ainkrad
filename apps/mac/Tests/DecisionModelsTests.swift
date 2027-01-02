import AinkradKit
import AinkradUI
import SwiftUI
import Testing

@testable import AinkradMac

/// Made-up decision models, limits and requests, as Core sends them.
@MainActor
protocol DecisionModelFixtures: DecisionFixtures {}

extension DecisionModelFixtures {
    func autonomy(
        asked: Int = 37, away: Bool = false, by: Components.Schemas.AwayBy? = nil, minutesAway: Double = 12,
        after: Int = 15
    ) -> Autonomy {
        Autonomy(
            paused: false, daily: 500, budgetUsd: 1, asked: asked, spentUsd: 0.0125, away: away, awayBy: by,
            awaySince: away ? now.addingTimeInterval(-minutesAway * 60) : nil, awayAfter: after, awayEdits: true,
            awayStop: 3)
    }

    var catalog: [DecisionModel] {
        [
            DecisionModel(
                id: "d1", name: "Harbor Decision 2", shape: .state, address: "https://api.harbor.example/v1/decisions",
                model: "harbor/decision-2.1", keySet: true),
            DecisionModel(
                id: "d2", name: "Local Lark", shape: .chat, address: "http://localhost:11434/v1/chat/completions",
                model: "lark-small-3", keySet: false, failed: "It didn’t answer within 5 seconds."),
        ]
    }

    /// A session's request: `allowed` is Ainkrad's pick, `against` what spoke against allowing it.
    func request(
        _ id: String, session: String = "s1", minutesAgo: Double = 1, against: String? = nil,
        level: Components.Schemas.DecisionLevel = .suggest, asked: Components.Schemas.DecisionAsk? = nil,
        open: Bool = false, answer: String? = nil
    ) -> CoreDecision {
        CoreDecision(
            id: id, at: now.addingTimeInterval(-minutesAgo * 60), kind: DecisionWords.permission, subject: session,
            level: level, decider: "rules", chosen: against == nil ? "allow" : "wait",
            candidates: [
                Candidate(id: "allow", label: "Allow once", rejected: against),
                Candidate(id: "wait", label: "Wait for you"),
            ], pick: against == nil ? "allow" : "wait", asked: asked, open: open, answer: answer)
    }

    /// Decisions with two models in the catalog: "keep" has one that decides, "permission" one beside its rules.
    func modelsModel(_ autonomy: Autonomy? = nil, decisions: [CoreDecision] = []) -> DecisionsModel {
        let stores = stores(decisions: decisions)
        stores.decisionModels.load(catalog)
        var keep = kind(
            DecisionWords.keep, "Whether something said is worth keeping", level: .suggest, checked: 41, right: 39,
            atLeast: 85)
        keep.model = .init(
            decider: "d1", live: true, tried: .init(right: 20, of: 20), agreed: .init(right: 31, of: 33), pass: 95)
        var permission = kind(
            DecisionWords.permission, "Whether a session’s request is allowed for you", level: .act, checked: 72,
            right: 72, atLeast: 96)
        permission.model = .init(decider: "d2", live: false, agreed: .init(right: 0, of: 0), pass: 95)
        stores.decisionKinds.load(stores.decisionKinds.records + [keep, permission])
        let model = DecisionsModel(stores: stores) { nil }
        model.took(autonomy ?? self.autonomy())
        return model
    }
}

@MainActor
struct DecisionModelsTests: DecisionModelFixtures {
    @Test func idleTurnsAwayOnAndOnlyItsOwnAwayOff() {
        #expect(IdleRule.change(autonomy(), idle: 14 * 60) == nil)
        #expect(IdleRule.change(autonomy(), idle: 15 * 60) == true)
        #expect(IdleRule.change(autonomy(after: 0), idle: 86_400) == nil, "Never")
        #expect(IdleRule.change(autonomy(away: true, by: .idle), idle: 2) == false, "the first input ends it")
        #expect(IdleRule.change(autonomy(away: true, by: .idle), idle: 20 * 60) == nil, "still idle")
        #expect(IdleRule.change(autonomy(away: true, by: .you), idle: 2) == nil, "the person's own Away stays")
        // Said back from another device while this Mac sat idle: Away waits for a key or pointer here.
        #expect(IdleRule.change(autonomy(), idle: 20 * 60, sinceBack: 20) == nil)
        #expect(IdleRule.change(autonomy(), idle: 15 * 60, sinceBack: 15 * 60 + 3) == true, "touched, then idle again")
    }

    @Test func comingBackSaysWhatHappenedMeanwhile() throws {
        let model = modelsModel(
            autonomy(away: true, by: .you),
            decisions: [
                request("a1", minutesAgo: 4, level: .act), request("a2", minutesAgo: 9, level: .act),
                request("before", minutesAgo: 40, level: .act),
                request("left", minutesAgo: 3, against: "You refused this command before"),
                request("w", minutesAgo: 2, asked: .suggest, open: true),
            ])
        #expect(model.back == nil)
        #expect(AwayWords.now(in: model).hasPrefix("Ainkrad allows edits inside a session’s folder for you."))
        model.took(autonomy(), at: now)
        let stretch = try #require(model.back)
        #expect(model.answered(during: stretch) == 2, "only what it allowed while away")
        // This Mac's clock behind Core's: still a summary, never a range built backwards.
        let behind = AwayStretch(since: stretch.since, until: stretch.since.addingTimeInterval(-90))
        #expect(
            model.answered(during: behind) == 2
                && AwayWords.back(behind, in: model)?.hasPrefix("Away for 1 minute.") == true)
        #expect(
            AwayWords.back(stretch, in: model)
                == "Away for 12 minutes. Ainkrad answered 2 requests for you. 1 decision waits. Each answer is in "
                + "Recent, with its reason.")
        #expect(
            AwayWords.waits((2, 1)) == "2 AI Sessions need you and 1 decision waits" && AwayWords.waits((0, 0)) == nil)
        // Away again: the welcome leaves, and the notice says who turned it on.
        model.took(autonomy(away: true, by: .idle), at: now)
        #expect(model.back == nil && AwayWords.title(autonomy(away: true, by: .idle)).contains("after 15 min without"))
    }

    @Test func aTypesModelSaysWhatItDoesThere() throws {
        let model = modelsModel()
        let keep = try #require(model.kinds.first { $0.id == DecisionWords.keep })
        let permission = try #require(model.kinds.first { $0.id == DecisionWords.permission })
        #expect(model.model(of: keep)?.name == "Harbor Decision 2")
        #expect(
            ModelWords.line(try #require(keep.model), decider: catalog[0], atLimit: false)
                == "Its yes or no decides in place of Ainkrad’s own score. 20 of 20 test cases right. Agreed with you "
                + "on 31 of 33.")
        let beside = try #require(permission.model)
        #expect(ModelWords.line(beside, decider: catalog[1], atLimit: false).hasPrefix("Its last call failed."))
        #expect(
            ModelWords.line(beside, decider: catalog[0], atLimit: true).hasPrefix("Not asked for the rest of today"))
        #expect(ModelWords.line(beside, decider: nil, atLimit: true) == "No model. Its rules decide alone.")
        #expect(!model.atLimit && modelsModel(autonomy(asked: 500)).atLimit)
        #expect(ModelWords.host(catalog[0].address) == "api.harbor.example" && ModelWords.money(0.0004) == "$0.0004")
    }

    @Test func aRequestShowsAinkradsPickOnlyWhenItsAnswerChecksNothing() {
        let decisions = [
            request("old", minutesAgo: 9), request("answered", minutesAgo: 5, answer: "allow"),
            request("new", minutesAgo: 1, against: "You allowed this command 1 of 3 times"),
            request("other", session: "s2", minutesAgo: 0.5),
        ]
        let pick = DecisionWords.pick(for: "s1", in: decisions)
        #expect(pick?.id == "new", "the newest one nobody answered")
        #expect(
            pick.map(DecisionWords.pickLine)
                == "Ainkrad leaves this one to you. You allowed this command 1 of 3 times.")
        #expect(DecisionWords.pickLine(decisions[0]) == "Allow once. Nothing spoke against allowing it once.")
        // An edit put to the person is a check of the pick: it stays hidden, as in Waiting. One Ainkrad answered
        // has no request left.
        #expect(DecisionWords.pick(for: "s1", in: [request("e", asked: .suggest, open: true)]) == nil)
        #expect(DecisionWords.pick(for: "s1", in: [request("a", level: .act)]) == nil)
        // The newest decision is the open request's: an older command nobody answered is not this edit's pick.
        let behind = [request("command", minutesAgo: 6), request("edit", minutesAgo: 1, asked: .suggest, open: true)]
        #expect(DecisionWords.pick(for: "s1", in: behind) == nil)
    }

    @Test func whatAinkradAllowedStaysWhatHappenedAfterACheck() {
        let line = { (decision: CoreDecision) in
            String(DecisionWords.line(decision, subject: "Refactor the importer").characters)
        }
        #expect(line(request("a", level: .act)) == "Allowed an edit by Refactor the importer while you were away")
        #expect(
            line(request("a", level: .act, asked: .spot, answer: "wait"))
                == "Allowed an edit by Refactor the importer while you were away", "a check doesn’t undo it")
        #expect(line(request("a", answer: "wait")) == "You said no to a request of Refactor the importer")
        // A command is named, and a request left to the person says where they answered.
        var command = request("a", against: "You allowed `gh run view` commands 1 of 3 times", answer: "wait")
        command.about = "gh run view 41 --log"
        #expect(line(command) == "You said no to gh run view 41 --log in Refactor the importer")
        #expect(DecisionWords.notes(command).last == "You said no in its session")
        command.answer = nil
        #expect(line(command) == "Left gh run view 41 --log in Refactor the importer for you")
        #expect(DecisionWords.notes(command).last == "Not asked")
        // And a spot check of one still counts as answered while away.
        let away = modelsModel(decisions: [request("a", level: .act, asked: .spot, answer: "allow")])
        #expect(away.answered(during: AwayStretch(since: now.addingTimeInterval(-600), until: now)) == 1)
    }

    @Test func aModelsTestAndKeyGoWithWhatWasTested() {
        var draft = ModelDraft(catalog[0])
        #expect(draft.keyKept, "the saved key is this address’s")
        draft.test = .init(ok: true, ms: 120)
        draft.name = "Harbor"
        #expect(draft.test != nil, "a name changes nothing about the model")
        draft.address = "https://api.harbor.example/v2/decisions"
        #expect(draft.test == nil && !draft.keyKept, "another address: untested, and Core drops its key")
        #expect(!ModelDraft().keyKept && !ModelDraft(catalog[1]).keyKept)
    }

    @Test func awaySaysWhyNothingIsAnsweredYet() {
        let model = modelsModel(autonomy(away: true, by: .you))
        var paused = autonomy(away: true, by: .you)
        paused.paused = true
        model.took(paused)
        #expect(AwayWords.now(in: model).hasPrefix("Nothing is answered for you: autonomy is paused."))
        var noEdits = autonomy(away: true, by: .you)
        noEdits.awayEdits = false
        model.took(noEdits)
        #expect(
            AwayWords.now(in: model).hasPrefix(
                "Nothing is answered for you: answering edits is turned off in Settings."))
        model.tab = .trust
        model.side = .models
        model.tab = .forYou
        #expect(model.side == .trust, "the models left the view with their tab")
    }

    @Test func onlyADecisionThatActedUnaskedCanBeCheckedAfterwards() {
        let model = modelsModel()
        #expect(model.canCheck(decision("r", level: .act)))
        #expect(!model.canCheck(decision("r", level: .suggest)), "nothing happened without the person")
        #expect(!model.canCheck(decision("r", level: .act, asked: .spot, answer: "m1")), "checked already")
        #expect(!model.canCheck(decision("r", level: .act, decider: "human")), "theirs")
    }

    @Test func testingANewModelAddsNothingUntilAddModel() async throws {
        let saved =
            #"{"id":"d9","name":"Quick Finch","shape":"state","address":"https://finch.example/v1","model":"finch-1","key_set":false}"#
        let core = FakeCore([
            "/deciders": [.json(200, saved)],
            "/deciders/d9/test": [.json(200, #"{"ok":false,"ms":5000,"failed":"It didn’t answer in time."}"#)],
            "/deciders/d9": [.json(204, "")],
        ])
        let connection = CoreConnection(
            endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: core)
        let stores = CoreStores()
        let model = DecisionsModel(stores: stores) { connection }
        var draft = ModelDraft()
        (draft.name, draft.address, draft.version) = ("Quick Finch", "https://finch.example/v1", "finch-1")
        model.editing = draft
        model.saveModel(test: true)
        #expect(model.testing, "the button says Testing…")
        try await until { model.editing?.test != nil }
        // Core had to hold it to ask it, but the sheet still adds it.
        #expect(model.editing?.adds == true)
        try await until { !model.asking }
        #expect(!model.testing)
        // A field changed: the answer was about what the fields said before.
        model.editing?.version = "finch-2"
        #expect(model.editing?.test == nil)
        model.cancelModel()
        try await until { stores.decisionModels.records.isEmpty }
        #expect(model.editing == nil)
        // A model of the catalog is changed, and Cancel leaves it there.
        stores.decisionModels.load(catalog)
        model.editing = ModelDraft(catalog[0])
        #expect(model.editing?.adds == false)
        model.cancelModel()
        #expect(stores.decisionModels.records.count == 2)
    }

    @Test func cancelWhileANewModelIsBeingSavedKeepsTheSheet() {
        let model = DecisionsModel(stores: CoreStores()) { nil }
        var draft = ModelDraft()
        (draft.name, draft.address, draft.version) = ("Quick Finch", "https://finch.example/v1", "finch-1")
        model.editing = draft
        model.saveModel(test: true)
        model.cancelModel()
        #expect(model.editing != nil, "closed now, the saved try would stay in the catalog")
    }

    private func until(_ done: @MainActor () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    @Test func autoAtTheStartWinsOverASavedModel() {
        let stores = CoreStores()
        stores.runners.load([
            Runner(
                id: "on", name: "box", platform: "linux", online: true,
                agents: [.init(id: "claude", name: "Claude Code", ready: true)], version: nil, lastSeenAt: nil)
        ])
        var draft = SessionDraft(runner: "on", agent: "claude")
        draft.preset.models = ["claude": "opus"]
        #expect(draft.startModel(in: stores) == "opus")
        draft.model = ""
        #expect(draft.startModel(in: stores) == nil, "Core picks")
    }
}

/// Pictures of the Models side, a type's model, the sheets, Away and Settings → Decisions, night and day, written to
/// the `AINKRAD_SHOTS` folder. Without it the test is skipped.
@MainActor
struct DecisionModelShotsTests: DecisionModelFixtures {
    @Test(.enabled(if: shots != nil)) func theModelScreensDraw() async throws {
        for night in [true, false] {
            for width: CGFloat in [640, 900, 1400] {
                let models = modelsModel()
                models.side = .models
                models.tab = .trust
                try await draw(DecisionsScreen(), models, "models", width: width, night: night)
                let trust = modelsModel()
                trust.tab = .trust
                try await draw(DecisionsScreen(), trust, "models-trust", width: width, night: night)
            }
            let none = DecisionsModel(stores: stores(decisions: [])) { nil }
            none.stores.decisionModels.load([])
            none.took(autonomy())
            none.side = .models
            try await draw(DecisionsScreen(), none, "models-empty", width: 1400, night: night)

            let away = modelsModel(
                autonomy(away: true, by: .idle),
                decisions: [request("a1", minutesAgo: 4, level: .act), request("w", asked: .suggest, open: true)])
            if var stopped = away.stores.sessions["s2"] {
                stopped.answersStopped = .refused
                away.stores.sessions.upsert(stopped)
            }
            for width: CGFloat in [640, 1400] {
                try await draw(DecisionsScreen(), away, "away", width: width, night: night)
            }
            away.took(autonomy(), at: now)
            try await draw(DecisionsScreen(), away, "away-back", width: 1400, night: night)

            // The sheets by themselves: shown as modals they would hold the app's one Esc owner, which other tests ask.
            let sheets = modelsModel()
            var draft = ModelDraft(catalog[0])
            draft.test = .init(ok: true, ms: 412)
            try await draw(ModelSheet(draft: .constant(draft)), sheets, "model-sheet", width: 640, night: night)
            try await draw(
                ModelSheet(draft: .constant(ModelDraft())), sheets, "model-sheet-new", width: 640, night: night)
            if let kind = sheets.kinds.first(where: { $0.id == DecisionWords.permission }) {
                try await draw(DecideSheet(kind: kind), sheets, "decide-sheet", width: 640, night: night)
                sheets.decideFailed = "It got 14 of 20 test cases right, and needs 19."
                try await draw(DecideSheet(kind: kind), sheets, "decide-sheet-failed", width: 640, night: night)
            }
            let settings = ScrollView { VStack(spacing: Space.s4) { DecisionsSettings() }.padding(Space.s5) }
            for width: CGFloat in [640, 900] {
                try await draw(settings, modelsModel(), "settings-decisions", width: width, night: night)
            }
        }
    }
}
