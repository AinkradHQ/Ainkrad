import AinkradKit
import Foundation
import Observation

@testable import AinkradMac

/// The tests' Lore: the made-up notes (`PreviewLoreSource`) underneath, every call recorded, and saves that can be
/// scripted to answer, fail, or wait until the test lets them go: in any order, so races can be played out.
@MainActor @Observable
final class FakeLoreSource: LoreSource {
    /// What a scripted save does.
    enum Step {
        /// Answer this instead of saving.
        case answer(SaveOutcome)
        case fail(CoreError)
        /// Wait until `release`, then do `then` (nil: save as the data does).
        indirect case hold(then: Step?)
    }

    let data: PreviewLoreSource
    let calls = FakeCalls()
    /// The next saves' steps, in order; past the end a save saves.
    var saves: [Step] = []
    /// Saves waiting for `release`, oldest first: (note id, body sent).
    private(set) var held: [(id: String, body: String)] = []
    @ObservationIgnored private var gates: [CheckedContinuation<Void, Never>] = []
    /// Opens of these notes wait until `releaseNote`.
    var holdNotes: Set<String> = []
    @ObservationIgnored private var noteGates: [String: CheckedContinuation<Void, Never>] = [:]
    /// AI access replies wait until `releaseAIAccess`.
    var holdAIAccess = false
    @ObservationIgnored private var aiGates: [CheckedContinuation<Void, Never>] = []
    var heldAIAccess: Int { aiGates.count }
    /// The bodies saved, in the order they reached the data.
    private(set) var saved: [(id: String, body: String, base: Int)] = []

    init(_ data: PreviewLoreSource = PreviewLoreSource()) { self.data = data }

    var asked: [String] { calls.asked }
    var failNext: CoreError? {
        get { calls.failNext }
        set { calls.failNext = newValue }
    }
    var all: [NoteItem] {
        get { data.all }
        set { data.all = newValue }
    }

    /// Lets the held save at `index` go on.
    func release(_ index: Int = 0) {
        let gate = gates.remove(at: index)
        held.remove(at: index)
        gate.resume()
    }

    // MARK: LoreSource

    var notes: [NoteItem] { data.notes }
    var trash: [NoteItem] { data.trash }
    var folders: [NoteFolder] { data.folders }
    var loaded: Bool { data.loaded }
    var reachable: Bool? {
        get { data.reachable }
        set { data.reachable = newValue }
    }

    func note(_ id: String) async throws(CoreError) -> NoteItem {
        try calls.call("note \(id)")
        if holdNotes.contains(id) {
            await withCheckedContinuation { noteGates[id] = $0 }
        }
        return try await data.note(id)
    }

    /// Lets a held open of `id` answer.
    func releaseNote(_ id: String) {
        holdNotes.remove(id)
        noteGates.removeValue(forKey: id)?.resume()
    }

    /// Whether an open of `id` is waiting.
    func isHoldingNote(_ id: String) -> Bool { noteGates[id] != nil }

    /// Every today's-note call fails with this while set (a Core down, or without Lore, for as long as a shot needs).
    var todayFails: CoreError?

    func today(template: String?) async throws(CoreError) -> NoteItem {
        try calls.call("today" + (template.map { " \($0)" } ?? ""))
        if let todayFails { throw todayFails }
        return try await data.today(template: template)
    }

    func create(title: String, folder: String?, template: String?) async throws(CoreError) -> NoteItem {
        try calls.call("create \(title)")
        return try await data.create(title: title, folder: folder, template: template)
    }

    func save(_ id: String, body: String, baseVersion: Int) async throws(CoreError) -> SaveOutcome {
        try calls.call("save \(id) \(baseVersion)")
        let step = saves.isEmpty ? nil : saves.removeFirst()
        return try await run(step, id: id, body: body, base: baseVersion)
    }

    private func run(_ step: Step?, id: String, body: String, base: Int) async throws(CoreError) -> SaveOutcome {
        switch step {
        case nil:
            saved.append((id, body, base))
            return try await data.save(id, body: body, baseVersion: base)
        case .answer(let outcome): return outcome
        case .fail(let error): throw error
        case .hold(let then):
            held.append((id, body))
            await withCheckedContinuation { gates.append($0) }
            return try await run(then, id: id, body: body, base: base)
        }
    }

    func trash(_ id: String) async throws(CoreError) {
        try calls.call("trash \(id)")
        try await data.trash(id)
    }

    func restore(_ id: String) async throws(CoreError) -> NoteItem {
        try calls.call("restore \(id)")
        return try await data.restore(id)
    }

    func deleteForever(_ id: String) async throws(CoreError) {
        try calls.call("delete \(id)")
        try await data.deleteForever(id)
    }

    func emptyTrash() async throws(CoreError) {
        try calls.call("empty")
        try await data.emptyTrash()
    }

    func duplicate(_ id: String) async throws(CoreError) -> NoteItem {
        try calls.call("duplicate \(id)")
        return try await data.duplicate(id)
    }

    func move(_ id: String, to folder: String?) async throws(CoreError) -> NoteItem {
        try calls.call("move \(id) \(folder ?? "-")")
        return try await data.move(id, to: folder)
    }

    func pin(_ id: String, _ pinned: Bool) async throws(CoreError) -> NoteItem {
        try calls.call("pin \(id) \(pinned)")
        return try await data.pin(id, pinned)
    }

    func versions(of id: String) async throws(CoreError) -> [NoteVersion] {
        try calls.call("versions \(id)")
        return try await data.versions(of: id)
    }

    func body(of id: String, version n: Int) async throws(CoreError) -> String {
        try calls.call("version \(id) \(n)")
        return try await data.body(of: id, version: n)
    }

    func restore(_ id: String, version n: Int) async throws(CoreError) -> NoteItem {
        try calls.call("restore \(id) v\(n)")
        return try await data.restore(id, version: n)
    }

    func search(_ query: String, titles: Bool, trash: Bool) async throws(CoreError) -> [NoteHit] {
        try calls.call("search \(query)")
        return try await data.search(query, titles: titles, trash: trash)
    }

    func backlinks(of id: String) async throws(CoreError) -> (linked: [Backlink], mentions: [Backlink]) {
        try calls.call("links \(id)")
        return try await data.backlinks(of: id)
    }

    func createFolder(named name: String) async throws(CoreError) -> NoteFolder {
        try calls.call("folder \(name)")
        return try await data.createFolder(named: name)
    }

    func renameFolder(_ id: String, to name: String) async throws(CoreError) {
        try calls.call("rename \(id) \(name)")
        try await data.renameFolder(id, to: name)
    }

    func deleteFolder(_ id: String) async throws(CoreError) {
        try calls.call("delete folder \(id)")
        try await data.deleteFolder(id)
    }

    func restoreFolder(_ id: String) async throws(CoreError) {
        try calls.call("restore folder \(id)")
        try await data.restoreFolder(id)
    }

    func aiAccess() async throws(CoreError) -> Bool {
        try calls.call("ai access")
        return try await data.aiAccess()
    }

    func setAIAccess(_ on: Bool) async throws(CoreError) -> Bool {
        try calls.call("ai access \(on)")
        // Core takes changes in the order sent; only the replies are held.
        let answer = try await data.setAIAccess(on)
        if holdAIAccess { await withCheckedContinuation { aiGates.append($0) } }
        return answer
    }

    /// Lets the held AI access reply at `index` go on.
    func releaseAIAccess(_ index: Int) { aiGates.remove(at: index).resume() }
}

/// Waits until `condition` holds (at most `seconds`), instead of a fixed sleep; false when it never did.
@MainActor @discardableResult
func until(_ seconds: Double = 2, _ condition: () -> Bool) async -> Bool {
    let end = Date.now.addingTimeInterval(seconds)
    while !condition() {
        if Date.now > end { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

extension PendingStore {
    /// Nothing on disk: a test that isn't about keeping text across launches.
    static let memory = PendingStore(folder: nil)
}
