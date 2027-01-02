import AinkradKit
import AinkradUI
import Foundation
import Observation

/// A memory being written in the Add sheet.
struct MemoryDraft: Identifiable, Equatable {
    let id = "add"
    var body = ""
    var why = ""
    var kind = MemoryKind.rule
    /// The project it is for; nil for every project.
    var project: String?
    /// The past-session line it is saved from.
    var source: RecordHit?
}

/// What AI Sessions in one place are told, in the sheet.
struct ToldPage: Identifiable, Equatable {
    let id = "told"
    let place: String
    let brief: Components.Schemas.Brief
}

/// One week of the Brain's measure: how often a prompt said again what an earlier session's did.
struct BrainWeek: Equatable, Identifiable {
    /// The week's Monday, as Core names it ("2026-12-28").
    let id: String
    let typed: Int
    let repeated: Int
}

/// The Brain's state: the memories are the shared stores'; this holds what is open on screen, searches past sessions
/// and sends the person's changes to Core.
@MainActor @Observable
final class BrainModel {
    let stores: CoreStores
    @ObservationIgnored private let connection: @MainActor () -> CoreConnection?
    @ObservationIgnored var showToast: (ToastItem) -> Void = { _ in }
    /// Opens an AI Session in its window.
    /// Opens a session at one of its lines (the `seq` of a hit or of a memory's source).
    @ObservationIgnored var openSession: (String, Int) -> Void = { _, _ in }

    /// The project whose memories show; nil for Everywhere.
    var place: String?
    /// The kind tab; nil for all.
    var kind: MemoryKind?
    var query = "" { didSet { if query != oldValue { search() } } }
    /// The row the keys act on.
    var selection: String?
    /// The memory shown in full.
    var opened: String?
    /// The memory being edited, and its text.
    var editing: String?
    var draft = ""
    /// The quick-add field.
    var quick = ""
    var adding: MemoryDraft?
    var told: ToldPage?

    /// The record's size, the model and the weekly measure, as `load()` read them. Nil until Core said.
    var status: Components.Schemas.BrainStatus?
    /// The model that words the Brain's suggestions, as Core holds it. Nil until Core said.
    private(set) var writer: Components.Schemas.BrainWriter?
    /// Lines of past sessions the search found, and whether it is still asking.
    var hits: [RecordHit] = []
    private(set) var searching = false
    @ObservationIgnored private var lookup: Task<Void, Never>?

    /// Changes whenever the connection does: the screen reads from Core again.
    var connectionID: ObjectIdentifier? { connection().map(ObjectIdentifier.init) }

    init(stores: CoreStores, connection: @escaping @MainActor () -> CoreConnection?) {
        self.stores = stores
        self.connection = connection
    }

    // MARK: Lists

    var memories: [BrainMemory] { stores.memories.records }
    var projects: [Project] {
        stores.projects.records.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Where a memory can apply, as a select offers it: Everywhere, then each project.
    var places: [CoreSelectOption<String?>] {
        [CoreSelectOption(String?.none, BrainWords.everywhere, symbol: "globe")]
            + projects.map { CoreSelectOption(Optional($0.id), $0.name, symbol: "folder") }
    }

    /// The place's name: a project's, or Everywhere.
    var placeName: String { name(of: place) }

    func name(of project: String?) -> String {
        project.map { stores.projects[$0]?.name ?? "a removed project" } ?? BrainWords.everywhere
    }

    func memories(in project: String?) -> [BrainMemory] { memories.filter { $0.projectId == project } }

    /// The place's memories of the kind its tab shows.
    var shown: [BrainMemory] { memories(in: place).filter { kind == nil || $0.kind == kind } }

    /// The memories the search finds, by every word of it, anywhere.
    var found: [BrainMemory] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return memories.filter { memory in
            let text = "\(memory.body) \(memory.why ?? "")".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The rows on screen, which the keys move through.
    var visible: [BrainMemory] { isSearching ? found : shown }

    /// The past-session line a memory was saved from is already a memory.
    func saved(_ hit: RecordHit) -> Bool {
        stores.memory(savedFrom: hit.seq, in: hit.sessionId) != nil
    }

    /// The last six weeks Core counted, oldest first, and this week's count (0 when it has no prompt yet).
    var weeks: [BrainWeek] {
        (status?.weeks ?? []).prefix(6).reversed().map {
            BrainWeek(id: $0.week, typed: Int($0.typed), repeated: Int($0.repeated))
        }
    }

    // MARK: Moving around

    func show(_ project: String?) {
        place = project
        kind = nil
        query = ""
        selection = nil
        opened = nil
        editing = nil
    }

    func move(_ step: Int) {
        let list = visible
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selection }.map { min(max($0 + step, 0), list.count - 1) } ?? 0
        selection = list[index].id
    }

    func toggle(_ id: String) {
        selection = id
        opened = opened == id ? nil : id
        editing = nil
    }

    func edit(_ memory: BrainMemory) {
        selection = memory.id
        opened = nil
        editing = memory.id
        draft = memory.body
    }

    // MARK: Core

    /// Reads the record's status and the weekly measure.
    func load() async {
        guard let connection = connection() else { return }
        status =
            (try? await connection.call { try await $0.getBrain(query: .init(weeks: 6)).ok.body.json }) ?? status
        await loadWriter()
    }

    /// Reads the writer of the Brain's suggestions.
    func loadWriter() async {
        guard let connection = connection() else { return }
        writer = (try? await connection.call { try await $0.getBrainWriter().ok.body.json }) ?? writer
    }

    /// Saves the writer. Without an address it is off and Core forgets its key; without `key` the saved one stays.
    func setWriter(address: String, model: String, key: String?, daily: Int?, picks: Int?) {
        send("Couldn't save the writer") { core in
            let body = Operations.SetBrainWriter.Input.Body.JsonPayload(
                address: address, model: model, key: key, daily: daily, picks: picks)
            self.writer = try await core.call { try await $0.setBrainWriter(body: .json(body)).ok.body.json }
            let off = self.writer?.address.isEmpty == true
            self.showToast(ToastItem(off ? "Writer off: nothing is proposed or picked" : "Writer saved", kind: .info))
        }
    }

    /// Saves the quick-add field as the tab's kind (a rule on All), for the place in view.
    func quickAdd() {
        let text = quick.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        quick = ""
        add(MemoryDraft(body: text, kind: kind ?? .rule, project: place)) {
            if self.quick.isEmpty { self.quick = text }
        }
    }

    /// Opens the Add sheet on a line of a past session, to reword it into a memory.
    func pick(_ hit: RecordHit) {
        adding = MemoryDraft(body: hit.snippet, project: hit.projectId, source: hit)
    }

    /// Saves what the prompt at `seq` of `session` asked to be remembered, on the person's click: Core saves such a
    /// line by itself only when it saw them type it.
    func remember(_ sentence: String, everywhere: Bool, from seq: Int, of session: Session) {
        let line = RecordHit(
            sessionId: session.id, sessionTitle: session.title, projectId: session.projectId, seq: Int64(seq),
            at: session.updatedAt, origin: .pasted, snippet: sentence, ranges: [])
        confirm(MemoryDraft(body: sentence, project: everywhere ? nil : session.projectId, source: line))
    }

    /// Whether a memory for that place says `sentence` already, however it got there.
    func knows(_ sentence: String, everywhere: Bool, in project: String) -> Bool {
        let plain = { (body: String) in body.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".! ")) }
        return memories.contains { $0.projectId == (everywhere ? nil : project) && plain($0.body) == plain(sentence) }
    }

    /// Why the Brain proposes nothing right now, when it doesn't: Core's reason, else its writer's last failure.
    var notLearning: String? { writer?.idle ?? writer?.failed.map { "A call to the writer failed. \($0)" } }

    /// Saves the Add sheet's memory and closes the sheet.
    func confirm(_ draft: MemoryDraft) {
        adding = nil
        add(draft) { if self.adding == nil { self.adding = draft } }
    }

    /// Saves a memory. `keep` puts what was written back where it was when Core doesn't take it.
    private func add(_ draft: MemoryDraft, orKeep keep: @escaping @MainActor () -> Void) {
        send("Couldn't save the memory", orKeep: keep) { core in
            let saved = try await core.call {
                try await $0.addMemory(
                    body: .json(
                        .init(
                            body: draft.body, kind: draft.kind, projectId: draft.project,
                            why: draft.why.isEmpty ? nil : draft.why, sessionId: draft.source?.sessionId,
                            seq: draft.source?.seq))
                ).created.body.json
            }
            self.landed(saved, select: true)
            let told = draft.project == nil ? "Every AI Session" : "AI Sessions in \(self.name(of: draft.project))"
            self.said("Saved. \(told) will be told, running ones with their next prompt.", undoing: saved)
        }
    }

    /// Saves the edit as a new version of the memory.
    func saveEdit() {
        guard let id = editing, let memory = stores.memories[id] else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = nil
        guard !text.isEmpty, text != memory.body else { return }
        change(id, .init(body: text), says: "Saved as a new version") {
            guard self.editing == nil else { return }
            self.editing = id
            self.draft = text
        }
    }

    func setKind(_ kind: MemoryKind, of memory: BrainMemory) {
        guard kind != memory.kind else { return }
        change(memory.id, .init(kind: kind), says: "Now a \(BrainWords.name(kind).lowercased())")
    }

    func move(_ memory: BrainMemory, to project: String?) {
        guard project != memory.projectId else { return }
        // "" is every project: the generated client drops a nil.
        change(memory.id, .init(projectId: project ?? ""), says: "Now applies to \(name(of: project))")
    }

    /// Makes the memory say again what it said in `version`.
    func restore(_ version: Components.Schemas.Memory.HistoryPayloadPayload, of memory: BrainMemory) {
        change(memory.id, .init(body: version.body, why: version.why ?? ""), says: "Restored")
    }

    /// Says a memory that needs a recheck or was archived still holds: AI Sessions are told it as a fact again.
    func stillHolds(_ memory: BrainMemory) {
        guard memory.standsToConfirm else { return }
        let archived = memory.archivedAt != nil
        send("Couldn't confirm the memory") { core in
            let held = try await core.call {
                try await $0.confirmMemory(path: .init(id: memory.id)).ok.body.json
            }
            self.stores.memories.upsert(held)
            self.showToast(
                ToastItem(
                    archived
                        ? "Brought back. AI Sessions are told it again."
                        : "Confirmed. AI Sessions are told it as a fact again."))
        }
    }

    func delete(_ memory: BrainMemory) {
        let next = visible.firstIndex { $0.id == memory.id }.flatMap { index in
            visible.indices.contains(index + 1) ? visible[index + 1].id : index > 0 ? visible[index - 1].id : nil
        }
        send("Couldn't delete the memory") { core in
            let gone = try await core.call {
                try await $0.deleteMemory(path: .init(id: memory.id)).ok.body.json
            }
            self.selection = next
            if self.opened == memory.id { self.opened = nil }
            try? await self.stores.memories.reload(using: core)
            self.said("Deleted. No AI Session is told it again.", undoing: gone)
        }
    }

    /// Asks Core what a session in the place in view is told, and shows it.
    func showTold() {
        let (project, name) = (place, placeName)
        send("Couldn't read what AI Sessions are told") { core in
            let brief = try await core.call {
                try await $0.getBrief(
                    query: .init(project: project, branchPrefix: Prefs.branchPrefix(.standard))
                ).ok.body.json
            }
            self.told = ToldPage(place: name, brief: brief)
        }
    }

    private func change(
        _ id: String, _ body: Operations.ChangeMemory.Input.Body.JsonPayload, says message: String,
        orKeep keep: @escaping @MainActor () -> Void = {}
    ) {
        send("Couldn't change the memory", orKeep: keep) { core in
            let changed = try await core.call {
                try await $0.changeMemory(path: .init(id: id), body: .json(body)).ok.body.json
            }
            self.landed(changed, select: false)
            self.said(message, undoing: changed)
        }
    }

    /// Shows a change's memory at once; Core's event loads the list again after it.
    private func landed(_ changed: Components.Schemas.MemoryChanged, select: Bool) {
        guard let memory = changed.memory else { return }
        stores.memories.upsert(memory)
        if select { selection = memory.id }
    }

    private func said(_ message: String, undoing changed: Components.Schemas.MemoryChanged) {
        showToast(ToastItem(message, action: .undo { self.undo(changed.change) }))
    }

    private func undo(_ change: Int64) {
        send("Couldn't undo") { core in
            let undone = try await core.call {
                try await $0.undoMemoryChange(path: .init(id: change)).ok.body.json
            }
            self.landed(undone, select: false)
            try? await self.stores.memories.reload(using: core)
        }
    }

    /// Searches past sessions for the query, a moment after the last key.
    private func search() {
        lookup?.cancel()
        let words = query.trimmingCharacters(in: .whitespaces)
        selection = nil
        opened = nil
        guard !words.isEmpty, let core = connection() else {
            hits = []
            searching = false
            return
        }
        searching = true
        lookup = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = try? await core.call {
                try await $0.searchRecord(query: .init(q: String(words.prefix(200)), limit: 12)).ok.body.json
            }
            guard !Task.isCancelled else { return }
            hits = found ?? []
            searching = false
        }
    }

    /// Runs one call to Core; a failure is a toast that starts with `failure`, after `keep` put back what the
    /// person wrote.
    private func send(
        _ failure: String, orKeep keep: @escaping @MainActor () -> Void = {},
        _ call: @escaping @MainActor (CoreConnection) async throws -> Void
    ) {
        Task {
            do {
                guard let core = connection() else { throw CoreError.unreachable }
                try await call(core)
            } catch {
                keep()
                showToast(ToastItem("\(failure). \(error.plain)", kind: .error))
            }
        }
    }
}
