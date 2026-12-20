#if DEBUG
import AinkradKit
import Foundation
import Observation

/// Made-up notes in memory (the mockup's: a fictional Harbor project, meetings, recipes), answering at once:
/// `-shellPreview`, the shots, and the tests' fake (`FakeLoreSource`) underneath. Never real data.
@MainActor @Observable
final class PreviewLoreSource: LoreSource {
    var all: [NoteItem]
    var folders: [NoteFolder]
    var versionsByNote: [String: [(NoteVersion, String)]] = [:]
    let loaded = true
    var reachable: Bool? = true
    @ObservationIgnored private var nextID = 0
    let now: Date

    init(now: Date = .now) {
        self.now = now
        let s = PreviewLoreData.self
        folders = s.folders
        all = s.notes(now: now)
        versionsByNote["rel"] = s.versions(now: now)
    }

    var notes: [NoteItem] { all.filter { $0.deletedAt == nil }.sorted { $0.updatedAt > $1.updatedAt } }
    var trash: [NoteItem] { all.filter { $0.deletedAt != nil }.sorted { $0.deletedAt! > $1.deletedAt! } }

    private func index(_ id: String) throws(CoreError) -> Int {
        guard let i = all.firstIndex(where: { $0.id == id }) else { throw .notFound(message: "No such note") }
        return i
    }

    private func newID() -> String {
        nextID += 1
        return "new\(nextID)"
    }

    private func edit(_ id: String, _ change: (inout NoteItem) -> Void) throws(CoreError) -> NoteItem {
        let i = try index(id)
        change(&all[i])
        return all[i]
    }

    func note(_ id: String) async throws(CoreError) -> NoteItem {
        return all[try index(id)]
    }

    func today(template: String?) async throws(CoreError) -> NoteItem {
        if let today = all.first(where: { $0.day != nil && $0.deletedAt == nil }) { return today }
        let note = NoteItem(
            id: newID(), folderID: "daily", body: PreviewLoreData.todayEmpty(now), day: "today", updatedAt: now)
        all.append(note)
        return note
    }

    func create(title: String, folder: String?, template: String?) async throws(CoreError) -> NoteItem {
        let from = template.flatMap { id in all.first { $0.id == id }?.body }
        var body = from ?? "# \(title)\n"
        if from != nil, let first = body.components(separatedBy: "\n").first, first.hasPrefix("# ") {
            body = "# \(title)" + body.dropFirst(first.count)
        }
        let note = NoteItem(id: newID(), folderID: folder, body: body, updatedAt: now)
        all.append(note)
        return note
    }

    func save(_ id: String, body: String, baseVersion: Int) async throws(CoreError) -> SaveOutcome {
        let old = all[try index(id)]
        let note = try edit(id) { note in
            note = NoteItem(
                id: id, folderID: old.folderID, body: body, pinned: old.pinned, version: old.version + 1,
                linkedCount: old.linkedCount, day: old.day, updatedAt: .now)
        }
        return .saved(note)
    }

    func trash(_ id: String) async throws(CoreError) {
        _ = try edit(id) { $0.deletedAt = .now }
    }

    func restore(_ id: String) async throws(CoreError) -> NoteItem {
        return try edit(id) { $0.deletedAt = nil }
    }

    func deleteForever(_ id: String) async throws(CoreError) {
        all.remove(at: try index(id))
    }

    func emptyTrash() async throws(CoreError) {
        all.removeAll { $0.deletedAt != nil }
    }

    func duplicate(_ id: String) async throws(CoreError) -> NoteItem {
        let old = all[try index(id)]
        let body = (old.body ?? "").replacingOccurrences(of: "# \(old.title)", with: "# \(old.title) copy")
        let copy = NoteItem(id: newID(), folderID: old.folderID, body: body, updatedAt: .now)
        all.append(copy)
        return copy
    }

    func move(_ id: String, to folder: String?) async throws(CoreError) -> NoteItem {
        return try edit(id) { $0.folderID = folder }
    }

    func pin(_ id: String, _ pinned: Bool) async throws(CoreError) -> NoteItem {
        return try edit(id) { $0.pinned = pinned }
    }

    func versions(of id: String) async throws(CoreError) -> [NoteVersion] {
        return versionsByNote[id]?.map(\.0) ?? []
    }

    func body(of id: String, version n: Int) async throws(CoreError) -> String {
        return versionsByNote[id]?.first { $0.0.n == n }?.1 ?? ""
    }

    func restore(_ id: String, version n: Int) async throws(CoreError) -> NoteItem {
        let body = versionsByNote[id]?.first { $0.0.n == n }?.1 ?? ""
        let old = all[try index(id)]
        return try edit(id) { note in
            note = NoteItem(
                id: id, folderID: old.folderID, body: body, pinned: old.pinned, version: old.version + 1,
                linkedCount: old.linkedCount, updatedAt: .now)
        }
    }

    func search(_ query: String, titles: Bool, trash: Bool) async throws(CoreError) -> [NoteHit] {
        if query.lowercased() == "rollback" { return PreviewLoreData.rollbackHits(all) }
        let words = query.lowercased()
        return (trash ? all : notes).compactMap { note in
            let line = ([note.title] + (note.body ?? note.preview).components(separatedBy: "\n"))
                .first { $0.lowercased().contains(words) }
            guard let line, let range = line.lowercased().range(of: words) else { return nil }
            let start = line.distance(from: line.startIndex, to: range.lowerBound)
            return NoteHit(note: note, snippet: line, marks: [start..<(start + words.count)])
        }
    }

    func backlinks(of id: String) async throws(CoreError) -> (linked: [Backlink], mentions: [Backlink]) {
        guard id == "rel" else { return ([], []) }
        return PreviewLoreData.backlinks(all)
    }

    func createFolder(named name: String) async throws(CoreError) -> NoteFolder {
        let folder = NoteFolder(id: newID(), name: name, position: folders.count)
        folders.insert(folder, at: max(0, folders.count - 1))
        return folder
    }

    func renameFolder(_ id: String, to name: String) async throws(CoreError) {
        if let i = folders.firstIndex(where: { $0.id == id }) { folders[i].name = name }
    }

    func deleteFolder(_ id: String) async throws(CoreError) {
        for i in all.indices where all[i].folderID == id { all[i].deletedAt = .now }
        folders.removeAll { $0.id == id }
    }

    func restoreFolder(_ id: String) async throws(CoreError) {
    }

    /// AI Sessions' notes tools, on as Core starts.
    var aiAccessOn = true

    func aiAccess() async throws(CoreError) -> Bool { aiAccessOn }

    func setAIAccess(_ on: Bool) async throws(CoreError) -> Bool {
        aiAccessOn = on
        return on
    }

}
#endif
