import AinkradKit
import AinkradUI
import Foundation

/// A decision model as the sheet edits it. The key is only ever typed: Core never shows a saved one.
struct ModelDraft: Identifiable {
    /// The model it changes; nil adds one.
    var model: String?
    /// Core holds it only because Test saved it: the sheet still adds it, and Cancel takes it away again.
    // ponytail: the try still counts in the day's questions, and the model shows in the list behind the sheet until
    // Cancel; a Core call that tests a draft would end both.
    fileprivate(set) var tried = false
    var name = "" { didSet { problem = nil } }
    var shape = Components.Schemas.DeciderShape.state { didSet { changed() } }
    var address = "" { didSet { changed() } }
    var version = "" { didSet { changed() } }
    var key = "" { didSet { changed() } }
    /// The address Core holds a key for. Core drops the key when the address changes: it was that address's.
    private var keyAt: String?
    /// What its last test said, while it is still the model that was tested.
    var test: Components.Schemas.DeciderTest?
    /// Why Core refused to save it.
    var problem: String?

    /// One sheet, whether it adds or changes: saving a new model keeps the sheet it was typed in.
    let id = UUID()

    init() {}

    init(_ model: DecisionModel) {
        self.model = model.id
        (name, shape, address, version) = (model.name, model.shape, model.address, model.model)
        keyAt = model.keySet ? model.address : nil
    }

    /// The saved key still goes with the address in the field.
    var keyKept: Bool { keyAt == address }

    /// The sheet adds a model: none is saved, or only its try is.
    var adds: Bool { model == nil || tried }

    /// A field that says what is asked changed: the last test and Core's refusal were about what it held before.
    private mutating func changed() { (test, problem) = (nil, nil) }

    /// Core holds the draft as `model` now: its key is saved, so the field is empty again.
    fileprivate mutating func saved(as model: DecisionModel, tried: Bool) {
        (self.model, key, self.tried) = (model.id, "", tried)
        keyAt = model.keySet ? model.address : nil
    }

    var complete: Bool { ![name, address, version].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty } }

    fileprivate var edit: Components.Schemas.DeciderEdit {
        .init(name: name, shape: shape, address: address, model: version, key: key.isEmpty ? nil : key)
    }
}

/// Decision models, Away and the person's own checks: what Decisions sends to Core beside answers and levels.
extension DecisionsModel {
    var models: [DecisionModel] { stores.decisionModels.records }

    /// The model a kind's question is put to, while the catalog has it.
    func model(of kind: DecisionKind) -> DecisionModel? { kind.model?.decider.flatMap { stores.decisionModels[$0] } }

    /// No model is asked for the rest of the day: the day's questions or dollars are used up.
    var atLimit: Bool {
        guard let autonomy else { return false }
        return autonomy.asked >= autonomy.daily || autonomy.spentUsd >= autonomy.budgetUsd
    }

    // MARK: The catalog

    /// Saves the model in the sheet, then closes it; with `test`, asks it one question and keeps the sheet open
    /// with the answer. A model can only be tested as Core holds it, so Test saves first; a new one saved that way is
    /// only tried (`ModelDraft.tried`) until Add Model keeps it.
    func saveModel(test: Bool) {
        guard let draft = editing, draft.complete, !asking else { return }
        let sheet = draft.id
        asking = true
        testing = test
        send("Couldn't save the model") { core in
            let saved = try await core.call {
                if let id = draft.model {
                    try await $0.updateDecider(path: .init(id: id), body: .json(draft.edit)).ok.body.json
                } else {
                    try await $0.addDecider(body: .json(draft.edit)).ok.body.json
                }
            }
            self.stores.decisionModels.upsert(saved)
            guard test else {
                self.edit(sheet) { $0 = nil }
                self.showToast(ToastItem("\(saved.name): saved"))
                return
            }
            self.edit(sheet) { $0?.saved(as: saved, tried: draft.adds) }
            let result = try await core.call { try await $0.testDecider(path: .init(id: saved.id)).ok.body.json }
            self.edit(sheet) { $0?.test = result }
            await self.load()
        } failed: { why in
            // Its sheet was closed meanwhile: the person still hears what went wrong.
            if !self.edit(sheet, { $0?.problem = why }) {
                self.showToast(ToastItem("\(draft.name): \(why)", kind: .error))
            }
        } finally: {
            (self.asking, self.testing) = (false, false)
        }
    }

    /// Closes the sheet. A model Core holds only because Test saved it goes away again: only Add Model adds one.
    /// Not while Core is asked: a new model still being saved would stay in the catalog behind the closed sheet.
    func cancelModel() {
        guard !asking else { return }
        let tried = editing.flatMap { $0.tried ? $0.model : nil }
        editing = nil
        guard let tried else { return }
        send("Couldn't take the tested model away again") { core in
            _ = try await core.call { try await $0.deleteDecider(path: .init(id: tried)).noContent }
            self.stores.decisionModels.remove(tried)
        }
    }

    /// Changes the sheet `sheet` while it is still the one open: a call that outlives its sheet says nothing to
    /// the next one. False when it is gone.
    @discardableResult
    private func edit(_ sheet: UUID, _ change: (inout ModelDraft?) -> Void) -> Bool {
        guard editing?.id == sheet else { return false }
        var draft = editing
        change(&draft)
        editing = draft
        return true
    }

    /// Takes the model in the sheet out of the catalog, and from every kind that has it.
    func deleteModel() {
        guard let id = editing?.model, let name = editing?.name else { return }
        editing = nil
        send("Couldn't delete \(name)") { core in
            _ = try await core.call { try await $0.deleteDecider(path: .init(id: id)).noContent }
            self.stores.decisionModels.remove(id)
            self.showToast(ToastItem("\(name): deleted", kind: .info))
        }
    }

    // MARK: A kind's model

    /// Gives a kind's question to a model, which is only recorded beside the rules; nil takes its model away.
    func give(_ model: DecisionModel?, to kind: DecisionKind) {
        guard model?.id != kind.model?.decider else { return }
        change(kind, decider: model?.id ?? "", live: nil) { changed in
            let name = DecisionWords.name(of: changed.id, in: self.kinds)
            self.showToast(
                ToastItem(model.map { "\($0.name) is asked beside the rules for \(name)" } ?? "\(name): no model"))
        }
    }

    /// Lets the model of the kind in the sheet decide. Core tries it on the kind's test cases first, and refuses
    /// one that gets too few right: the sheet then says so and stays.
    func letDecide() {
        guard let kind = deciding, let model = model(of: kind), !asking else { return }
        asking = true
        decideFailed = nil
        send("Couldn't let \(model.name) decide") { core in
            let changed = try await self.patch(kind, decider: model.id, live: true, on: core)
            self.deciding = nil
            let tried = changed.model?.tried.map { " It got \($0.right) of \($0.of) test cases right." } ?? ""
            self.showToast(
                ToastItem(
                    "\(model.name) now decides for \(DecisionWords.name(of: kind.id, in: self.kinds)).\(tried)",
                    action: .undo {
                        // Only while it is still that model's: Undo never puts back one replaced since.
                        guard let now = self.kinds.first(where: { $0.id == changed.id }),
                            now.model?.decider == model.id
                        else { return }
                        self.onlyRecord(now)
                    }))
            await self.load()
        } failed: { why in
            self.decideFailed = why
        } finally: {
            self.asking = false
        }
    }

    /// The kind's model is only recorded again, and its rules decide.
    func onlyRecord(_ kind: DecisionKind) {
        guard let decider = kind.model?.decider else { return }
        change(kind, decider: decider, live: nil) { changed in
            self.showToast(
                ToastItem("\(DecisionWords.name(of: changed.id, in: self.kinds)): the rules decide again", kind: .info))
        }
    }

    private func change(
        _ kind: DecisionKind, decider: String, live: Bool?, then done: @escaping @MainActor (DecisionKind) -> Void
    ) {
        send("Couldn't change \(DecisionWords.name(of: kind.id, in: kinds))") { core in
            done(try await self.patch(kind, decider: decider, live: live, on: core))
        }
    }

    private func patch(
        _ kind: DecisionKind, decider: String, live: Bool?, on core: CoreConnection
    ) async throws -> DecisionKind {
        let changed = try await core.call {
            try await $0.updateDecisionKind(path: .init(id: kind.id), body: .json(.init(decider: decider, live: live)))
                .ok.body.json
        }
        stores.decisionKinds.upsert(changed)
        return changed
    }

    // MARK: Autonomy

    /// "I'm Away" and "I'm Back", as the person's own switch.
    func toggleAway() {
        guard let autonomy else { return }
        let away = !autonomy.away
        update(
            .init(away: away, awayBy: away ? .you : nil),
            failure: away ? "Couldn't turn Away on" : "Couldn't turn Away off"
        ) { _ in
            self.showToast(
                ToastItem(
                    away ? "Away: Ainkrad answers what your rules allow" : "Back: everything asks you again",
                    kind: .info))
        }
    }

    /// This Mac says the person is away, or back, after no key or pointer. It waits for Core's answer, so the
    /// next look at the idle time sees it, and says nothing when Core can't be reached: the look after tries again.
    func idled(_ away: Bool) async {
        guard let core = connection() else { return }
        let change = Operations.UpdateAutonomy.Input.Body.JsonPayload(away: away, awayBy: away ? .idle : nil)
        guard let next = try? await core.call({ try await $0.updateAutonomy(body: .json(change)).ok.body.json })
        else { return }
        took(next)
        // Idle turns it on without a word: the person is not there to read it. Back, they are told what happened
        // wherever they are; Decisions keeps it in view.
        if !away, let back, let words = AwayWords.back(back, in: self) { showToast(ToastItem(words, kind: .info)) }
    }

    /// Changes the day's limits for models or what Away may do; what is left out stays.
    func update(
        _ change: Operations.UpdateAutonomy.Input.Body.JsonPayload, failure: String = "Couldn't save the setting",
        then done: @escaping @MainActor (Autonomy) -> Void = { _ in }
    ) {
        send(failure) { core in
            let autonomy = try await core.call { try await $0.updateAutonomy(body: .json(change)).ok.body.json }
            self.took(autonomy)
            done(autonomy)
        }
    }

    /// The requests Ainkrad answered for the person during a time away. It answers none once they are back, so
    /// the stretch's start is the only bound (both are Core's clock).
    func answered(during stretch: AwayStretch) -> Int {
        stores.decisions.records.count {
            // One in ten comes back to the person as a spot check: it was answered all the same.
            $0.kind == DecisionWords.permission && $0.level == .act && $0.decider != "human"
                && ($0.asked == nil || $0.asked == .spot) && $0.chosen == DecisionWords.allow
                && $0.at >= stretch.since
        }
    }

    // MARK: The person's own check

    /// Whether the person can still say what they would have picked: it acted without asking, and had a choice.
    func canCheck(_ decision: CoreDecision) -> Bool {
        decision.level == .act && decision.asked == nil && decision.answer == nil && !decision.open
            && decision.decider != "human" && DecisionWords.options(of: decision).count > 1
    }

    /// The person's own spot check of a decision that acted: what happened stays, and it counts for its kind.
    func check(_ decision: CoreDecision, with candidate: String) {
        send("Couldn't check the decision") { core in
            let checked = try await core.call {
                try await $0.answerDecision(path: .init(id: decision.id), body: .json(.init(chosen: candidate))).ok
                    .body.json
            }
            self.stores.decisions.upsert(checked)
            let kind = DecisionWords.name(of: decision.kind, in: self.kinds)
            self.showToast(
                ToastItem(
                    checked.right == true ? "Counted as right for \(kind)" : "Counted as a miss for \(kind)",
                    kind: .info))
        }
    }
}
