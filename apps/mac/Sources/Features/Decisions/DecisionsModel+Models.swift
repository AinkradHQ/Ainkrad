import AinkradKit
import AinkradUI
import Foundation

/// A decision model as the sheet edits it. The key is only ever typed: Core never shows a saved one.
struct ModelDraft: Identifiable {
    /// The model it changes; nil adds one.
    var model: String?
    var name = ""
    var shape = Components.Schemas.DeciderShape.state
    var address = ""
    var version = ""
    var key = ""
    var keySet = false
    /// What its last test said.
    var test: Components.Schemas.DeciderTest?
    /// Why Core refused to save it.
    var problem: String?

    /// One sheet, whether it adds or changes: saving a new model keeps the sheet it was typed in.
    let id = UUID()

    init() {}

    init(_ model: DecisionModel) {
        self.model = model.id
        (name, shape, address, version, keySet) = (model.name, model.shape, model.address, model.model, model.keySet)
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
    /// with the answer. A model can only be tested as Core holds it, so Test saves first.
    func saveModel(test: Bool) {
        guard let draft = editing, draft.complete, !asking else { return }
        asking = true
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
                self.editing = nil
                self.showToast(ToastItem("\(saved.name): saved"))
                return
            }
            // The key is saved now: the field is empty again, as for any saved model.
            self.editing?.model = saved.id
            self.editing?.key = ""
            self.editing?.keySet = saved.keySet
            self.editing?.problem = nil
            let result = try await core.call { try await $0.testDecider(path: .init(id: saved.id)).ok.body.json }
            self.editing?.test = result
            await self.load()
        } failed: { why in
            self.editing?.problem = why
        } finally: {
            self.asking = false
        }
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
                    action: .undo { self.onlyRecord(changed) }))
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

    /// Says the person is away, or back. `by` is who says so: the person, or this Mac after no key or pointer.
    func setAway(_ away: Bool, by: Components.Schemas.AwayBy = .you) {
        guard let autonomy, autonomy.away != away else { return }
        update(
            .init(away: away, awayBy: away ? by : nil),
            failure: away ? "Couldn't turn Away on" : "Couldn't turn Away off"
        ) { _ in
            // Idle turns it on without a word: the person is not there to read it. Back, they are told what
            // happened wherever they are; Decisions keeps it in view.
            guard by == .you else {
                if !away, let back = self.back {
                    self.showToast(ToastItem(AwayWords.back(back, in: self), kind: .info))
                }
                return
            }
            self.showToast(
                ToastItem(
                    away ? "Away: Ainkrad answers what your rules allow" : "Back: everything asks you again",
                    kind: .info))
        }
    }

    /// "I'm Away" and "I'm Back", as the person's own switch.
    func toggleAway() { setAway(autonomy?.away != true) }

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
            $0.kind == DecisionWords.permission && $0.level == .act && $0.decider != "human" && $0.asked == nil
                && $0.chosen == DecisionWords.allow && $0.at >= stretch.since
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
