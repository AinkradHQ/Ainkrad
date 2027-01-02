import AinkradKit
import AinkradUI
import Foundation
import Observation

/// Decisions' state: what waits for the person, what Core decided lately, and how far each kind is trusted. The
/// records are the shared stores'; this holds what is open on screen and sends the person's answers to Core.
@MainActor @Observable
final class DecisionsModel {
    let stores: CoreStores
    @ObservationIgnored let connection: @MainActor () -> CoreConnection?
    @ObservationIgnored var showToast: (ToastItem) -> Void = { _ in }
    /// Shows the Decisions window; set by the app.
    @ObservationIgnored var bringToFront: @MainActor () -> Void = {}

    /// How far Core may go by itself: paused, away, the day's limits for models. Nil until Core said.
    private(set) var autonomy: Autonomy?
    /// The person came back from Away just now: what happened meanwhile, until they close it.
    var back: AwayStretch?
    /// When they were last said to be back, for the idle rule.
    @ObservationIgnored private(set) var backAt: Date?
    /// The Trust column shows the types, or the catalog of models.
    var side = DecisionsSide.trust
    /// The model being added or changed.
    var editing: ModelDraft?
    /// The kind whose model is about to decide, and why it can't after its try failed.
    var deciding: DecisionKind?
    var decideFailed: String?
    /// A model is being tried or tested: one call to it at a time.
    var asking = false
    /// The model in the sheet is being asked its test question (`asking` is true then too).
    var testing = false
    var query = ""
    /// The waiting decision shown in full; the first one when it is nil or gone.
    var selection: String?
    /// The decision whose route and options are open.
    var opened: String?
    /// The kind whose evidence is open.
    var evidence: String?
    /// The kind the person is about to let act.
    var promoting: DecisionKind?
    /// A blind answer just given: it stays in view to show whether Ainkrad picked the same.
    private(set) var revealed: CoreDecision?
    /// The screen shows both columns, set from its width: the tab then hides nothing.
    var wide = false
    /// The narrow layout's tab.
    var tab = DecisionsTab.forYou {
        // The models are out of view with the Trust tab: ⌘N is a new session again.
        didSet { if tab != .trust { side = .trust } }
    }
    /// The search field has the cursor: its own Esc clears it.
    @ObservationIgnored var searching = false
    /// The decisions whose answer is on its way to Core.
    @ObservationIgnored private var answering: Set<String> = []
    /// How often Core's word on autonomy came in, so a slower read never replaces a newer one.
    @ObservationIgnored private var takes = 0

    /// Acting is paused everywhere. Nil until Core said.
    var paused: Bool? { autonomy?.paused }

    /// Changes whenever the connection does: the screen reads from Core again.
    var connectionID: ObjectIdentifier? { connection().map(ObjectIdentifier.init) }

    init(stores: CoreStores, connection: @escaping @MainActor () -> CoreConnection?) {
        self.stores = stores
        self.connection = connection
    }

    // MARK: Lists

    var kinds: [DecisionKind] { stores.decisionKinds.records }

    /// What waits for an answer, the oldest first, after the blind answer still in view. A lesson waits
    /// once its sentence is loaded: it is never answered unseen.
    var waiting: [CoreDecision] {
        let open = stores.decisions.records
            .filter { $0.open && DecisionWords.shows($0, in: stores) }
            .sorted { $0.at < $1.at }
        return (revealed.map { [$0] } ?? []) + open
    }

    /// How many wait for an answer: a blind check just answered stays in view, but waits for nothing.
    var waitingCount: Int { waiting.count { $0.open } }

    /// The waiting decision shown in full.
    var current: CoreDecision? { waiting.first { $0.id == selection } ?? waiting.first }

    /// Puts one waiting decision in view, whatever was open last: "Open Decisions" on a session that waited landed
    /// on the models catalog, the waiting item behind another tab (2027-01-01 walk).
    func show(_ id: String) {
        selection = id
        tab = .forYou
    }

    /// Puts one type's trust in view, its evidence open.
    func show(kind: String) {
        (tab, side, evidence) = (.trust, .trust, kind)
    }

    /// What waits on the person: the AI Sessions that need them, and the decisions that wait beside those. A
    /// session's own request is counted once, as its session ("Nothing waits for you" stood beside a bell that
    /// said "1 needs you").
    var needing: (sessions: Int, decisions: Int) {
        let sessions = Set(stores.sessions.records.filter(\.needsYou).map(\.id))
        let decisions = waiting.count {
            $0.open && !($0.kind == DecisionWords.permission && $0.subject.map(sessions.contains) == true)
        }
        return (sessions.count, decisions)
    }

    /// The decision in view is the blind answer just given.
    var revealedInView: Bool { revealed != nil && current?.id == revealed?.id }

    /// Answered and unasked decisions the search finds, newest first, by day.
    var recent: [(day: Date, decisions: [CoreDecision])] {
        let found = stores.decisions.records.filter { decision in
            !decision.open && decision.id != revealed?.id && matches(decision)
        }
        return Dictionary(grouping: found) { Calendar.current.startOfDay(for: $0.at) }
            .sorted { $0.key > $1.key }
            .map { (day: $0.key, decisions: $0.value) }
    }

    private func matches(_ decision: CoreDecision) -> Bool {
        guard !query.isEmpty else { return true }
        let words =
            [subject(of: decision), DecisionWords.name(of: decision.kind, in: kinds)]
            + decision.candidates.map(\.label)
        return words.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    func suggestion(of decision: CoreDecision) -> BrainSuggestion? { stores.suggestion(of: decision) }
    func subject(of decision: CoreDecision) -> String { stores.subject(of: decision) }
    func context(of decision: CoreDecision) -> String { stores.context(of: decision) }

    // MARK: Core

    /// Reads how far Core may go by itself.
    func load() async {
        guard let connection = connection() else { return }
        // Core said something newer while this was on its way: that stays. A read is not news itself, so two
        // reads at once both count.
        let before = takes
        if let autonomy = try? await connection.call({ try await $0.getAutonomy().ok.body.json }), takes == before {
            took(autonomy)
            takes = before
        }
    }

    /// Signed out: what that Core said about autonomy is no one's any more.
    func left() {
        (autonomy, back) = (nil, nil)
        takes += 1
    }

    /// Core's events the stores don't keep.
    func heard(_ event: Event) {
        if event.kind == "autonomy.changed", let autonomy = try? event.data(as: Autonomy.self) { took(autonomy) }
        // A model was asked: the day's use moved, and Core only says so when a limit is changed.
        if event.kind == "decision.made", (try? event.data(as: CoreDecision.self))?.model != nil {
            Task { await load() }
        }
    }

    /// Core's word on autonomy. Coming back from Away opens the summary of what happened meanwhile.
    func took(_ next: Autonomy, at now: Date = .now) {
        if autonomy?.away == true, !next.away {
            backAt = now
            if let since = autonomy?.awaySince { back = AwayStretch(since: since, until: now) }
        }
        // Away again: the welcome is over ("Welcome back" stood above "You're away").
        if next.away { back = nil }
        autonomy = next
        takes += 1
    }

    /// Sends the person's choice. A blind answer stays in view until [`dismiss`]; given `inPlace` (outside
    /// Decisions, on a session's card), a toast says whether Ainkrad picked the same, with the way to the why.
    func answer(_ decision: CoreDecision, with candidate: String, inPlace: Bool = false) {
        guard DecisionWords.sessionToAnswerIn(decision) == nil else { return }
        // One answer per decision: a second key press while the first is on its way is dropped.
        guard answering.insert(decision.id).inserted else { return }
        send("Couldn't send your answer") { core in
            let answered = try await core.call {
                try await $0.answerDecision(path: .init(id: decision.id), body: .json(.init(chosen: candidate))).ok
                    .body.json
            }
            self.stores.decisions.upsert(answered)
            if decision.asked == .suggest {
                self.selection = nil
            } else if inPlace {
                self.tell(answered)
            } else {
                self.revealed = answered
                self.selection = answered.id
            }
        } finally: {
            self.answering.remove(decision.id)
        }
    }

    /// After a blind answer given outside Decisions: a toast says whether Ainkrad picked the same, and leads to the
    /// why.
    private func tell(_ answered: CoreDecision) {
        let why = ToastAction.custom("See Why") { [weak self] in
            self?.revealed = answered
            self?.show(answered.id)
            self?.bringToFront()
        }
        showToast(ToastItem(DecisionWords.reveal(answered), kind: .info, action: why))
    }

    /// When another decision came into view, under the keys and the pointer.
    @ObservationIgnored private var changedAt = Date.distantPast

    func inViewChanged() { changedAt = .now }

    /// Accepts Ainkrad's pick of the decision in view, when it was shown.
    func acceptPick() {
        guard Settle.passed(since: changedAt), let decision = current, decision.open, decision.asked == .suggest,
            let pick = decision.pick
        else {
            return
        }
        answer(decision, with: pick)
    }

    /// Answers the decision in view with its `number`th usable option, counted from 1.
    func choose(_ number: Int) {
        guard Settle.passed(since: changedAt), let decision = current, decision.open else { return }
        let options = DecisionWords.options(of: decision)
        if options.indices.contains(number - 1) { answer(decision, with: options[number - 1].id) }
    }

    func dismiss() {
        revealed = nil
        selection = nil
    }

    /// Moves the full view to the next or previous waiting decision.
    func move(_ step: Int) {
        let list = waiting
        guard let index = list.firstIndex(where: { $0.id == current?.id }) else { return }
        selection = list[min(max(index + step, 0), list.count - 1)].id
    }

    /// Sets a kind's level. Acting asks first, with the evidence.
    func set(_ level: Components.Schemas.DecisionLevel, for kind: DecisionKind) {
        guard level != kind.level else { return }
        guard level != .act else {
            if kind.evidence.ready {
                promoting = kind
            } else {
                showToast(ToastItem(DecisionWords.notReady(kind), kind: .info))
            }
            return
        }
        apply(level, to: kind, undo: kind.level == .act ? nil : kind.level)
    }

    /// Lets the kind in the sheet act.
    func promote() {
        guard let kind = promoting else { return }
        promoting = nil
        apply(.act, to: kind, undo: kind.level)
    }

    private func apply(
        _ level: Components.Schemas.DecisionLevel, to kind: DecisionKind,
        undo: Components.Schemas.DecisionLevel?
    ) {
        send("Couldn't change \(DecisionWords.name(of: kind.id, in: kinds))") { core in
            let changed = try await core.call {
                try await $0.updateDecisionKind(path: .init(id: kind.id), body: .json(.init(level: level))).ok.body
                    .json
            }
            self.stores.decisionKinds.upsert(changed)
            let message = "\(DecisionWords.name(of: kind.id, in: self.kinds)): \(DecisionWords.title(level))"
            self.showToast(
                ToastItem(message, action: undo.map { back in .undo { self.apply(back, to: changed, undo: nil) } }))
        }
    }

    /// Pauses acting everywhere, or resumes it.
    func togglePause() {
        let next = !(paused ?? false)
        send(next ? "Couldn't pause autonomy" : "Couldn't resume autonomy") { core in
            self.took(
                try await core.call { try await $0.updateAutonomy(body: .json(.init(paused: next))).ok.body.json })
            self.showToast(
                ToastItem(next ? "Autonomy paused: everything asks you first" : "Autonomy resumed", kind: .info))
        }
    }

    /// Runs one call to Core; a failure is a toast that starts with `failure`, or goes to `failed` (a sheet that
    /// stays open says it in place).
    func send(
        _ failure: String, _ call: @escaping @MainActor (CoreConnection) async throws -> Void,
        failed: (@MainActor (String) -> Void)? = nil, finally done: @escaping @MainActor () -> Void = {}
    ) {
        Task {
            defer { done() }
            do {
                guard let core = connection() else { throw CoreError.unreachable }
                try await call(core)
            } catch {
                if let failed {
                    failed(error.plain)
                } else {
                    showToast(ToastItem("\(failure). \(error.plain)", kind: .error))
                }
            }
        }
    }
}

extension CoreStores {
    /// The lesson a `brain.keep` decision is about, while Core lists it.
    func suggestion(of decision: CoreDecision) -> BrainSuggestion? {
        decision.kind == DecisionWords.keep ? decision.subject.flatMap { suggestions[$0] } : nil
    }

    /// What a decision is about, as the person named it: the AI Session's title, or the lesson's sentence.
    func subject(of decision: CoreDecision) -> String {
        if decision.kind == DecisionWords.keep { return suggestion(of: decision)?.body ?? "a lesson" }
        return decision.subject.flatMap { sessions[$0]?.title } ?? "an AI Session"
    }

    /// "Northwind Atlas · claude · on build-box": where the decision's AI Session is. A held session's machine is
    /// left out: until its questions are answered it is only Ainkrad's pick, which a blind check hides.
    func context(of decision: CoreDecision) -> String {
        if let suggestion = suggestion(of: decision) {
            return [suggestion.projectId.flatMap { projects[$0]?.name }, DecisionWords.signal(of: suggestion)]
                .compactMap(\.self).joined(separator: " · ")
        }
        guard let session = decision.subject.flatMap({ sessions[$0] }) else { return "" }
        let machine = held(session.id) ? nil : runners[session.runnerId]?.name
        return [projects[session.projectId]?.name, session.agent, machine.map { "on \($0)" }]
            .compactMap(\.self).joined(separator: " · ")
    }

    /// A decision about this AI Session waits for the person, so its start is held and its machine and account are
    /// still open.
    func held(_ session: String) -> Bool { holding(session) != nil }

    /// The waiting decision that holds this AI Session's start: the oldest, as Decisions lists them.
    func holding(_ session: String) -> CoreDecision? {
        decisions.records.filter { $0.open && $0.subject == session && $0.asked != .spot }.min { $0.at < $1.at }
    }
}

/// The narrow layout's two tabs.
enum DecisionsTab: Hashable, Sendable {
    case forYou, trust
}

/// The two sides of the Trust column.
enum DecisionsSide: Hashable, Sendable {
    case trust, models
}

/// A time the person was away, for the summary shown when they come back: `since` by Core's clock, `until` by this
/// Mac's. They can disagree, so the two are never a range.
struct AwayStretch: Equatable {
    let since: Date
    let until: Date
}
