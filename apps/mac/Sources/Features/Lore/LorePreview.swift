#if DEBUG
import AinkradEditor
import AinkradKit
import Foundation
import Observation

/// Made-up notes in memory (the mockup's: a fictional Harbor project, meetings, recipes), answering at once and recording
/// what it was asked: `-shellPreview` and the tests. Never real data.
@MainActor @Observable
final class PreviewLoreSource: LoreSource {
    var all: [NoteItem]
    var folders: [NoteFolder]
    var versionsByNote: [String: [(NoteVersion, String)]] = [:]
    let loaded = true
    /// What was asked, in order ("save not_rel 14", "trash not_rb").
    private(set) var asked: [String] = []
    /// The next call fails with this, once.
    var failNext: CoreError?
    /// The next save answers this instead of saving.
    var nextSave: SaveOutcome?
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

    private func call(_ words: String) throws(CoreError) {
        asked.append(words)
        if let failure = failNext {
            failNext = nil
            throw failure
        }
    }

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
        try call("note \(id)")
        return all[try index(id)]
    }

    func today(template: String?) async throws(CoreError) -> NoteItem {
        try call("today")
        if let today = all.first(where: { $0.day != nil && $0.deletedAt == nil }) { return today }
        let note = NoteItem(
            id: newID(), folderID: "daily", body: PreviewLoreData.todayEmpty(now), day: "today", updatedAt: now)
        all.append(note)
        return note
    }

    func create(title: String, folder: String?, template: String?) async throws(CoreError) -> NoteItem {
        try call("create \(title)")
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
        try call("save \(id) \(baseVersion)")
        if let next = nextSave {
            nextSave = nil
            return next
        }
        let old = all[try index(id)]
        let note = try edit(id) { note in
            note = NoteItem(
                id: id, folderID: old.folderID, body: body, pinned: old.pinned, version: old.version + 1,
                linkedCount: old.linkedCount, day: old.day, updatedBy: "studio-mac", updatedAt: .now)
        }
        return .saved(note)
    }

    func trash(_ id: String) async throws(CoreError) {
        try call("trash \(id)")
        _ = try edit(id) { $0.deletedAt = .now }
    }

    func restore(_ id: String) async throws(CoreError) -> NoteItem {
        try call("restore \(id)")
        return try edit(id) { $0.deletedAt = nil }
    }

    func deleteForever(_ id: String) async throws(CoreError) {
        try call("delete \(id)")
        all.remove(at: try index(id))
    }

    func emptyTrash() async throws(CoreError) {
        try call("empty")
        all.removeAll { $0.deletedAt != nil }
    }

    func duplicate(_ id: String) async throws(CoreError) -> NoteItem {
        try call("duplicate \(id)")
        let old = all[try index(id)]
        let body = (old.body ?? "").replacingOccurrences(of: "# \(old.title)", with: "# \(old.title) copy")
        let copy = NoteItem(id: newID(), folderID: old.folderID, body: body, updatedAt: .now)
        all.append(copy)
        return copy
    }

    func move(_ id: String, to folder: String?) async throws(CoreError) -> NoteItem {
        try call("move \(id) \(folder ?? "-")")
        return try edit(id) { $0.folderID = folder }
    }

    func pin(_ id: String, _ pinned: Bool) async throws(CoreError) -> NoteItem {
        try call("pin \(id) \(pinned)")
        return try edit(id) { $0.pinned = pinned }
    }

    func versions(of id: String) async throws(CoreError) -> [NoteVersion] {
        try call("versions \(id)")
        return versionsByNote[id]?.map(\.0) ?? []
    }

    func body(of id: String, version n: Int) async throws(CoreError) -> String {
        try call("version \(id) \(n)")
        return versionsByNote[id]?.first { $0.0.n == n }?.1 ?? ""
    }

    func restore(_ id: String, version n: Int) async throws(CoreError) -> NoteItem {
        try call("restore \(id) v\(n)")
        let body = versionsByNote[id]?.first { $0.0.n == n }?.1 ?? ""
        let old = all[try index(id)]
        return try edit(id) { note in
            note = NoteItem(
                id: id, folderID: old.folderID, body: body, pinned: old.pinned, version: old.version + 1,
                linkedCount: old.linkedCount, updatedAt: .now)
        }
    }

    func search(_ query: String, titles: Bool, trash: Bool) async throws(CoreError) -> [NoteHit] {
        try call("search \(query)")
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
        try call("links \(id)")
        guard id == "rel" else { return ([], []) }
        return PreviewLoreData.backlinks(all)
    }

    func createFolder(named name: String) async throws(CoreError) -> NoteFolder {
        try call("folder \(name)")
        let folder = NoteFolder(id: newID(), name: name, position: folders.count)
        folders.insert(folder, at: max(0, folders.count - 1))
        return folder
    }

    func renameFolder(_ id: String, to name: String) async throws(CoreError) {
        try call("rename \(id) \(name)")
        if let i = folders.firstIndex(where: { $0.id == id }) { folders[i].name = name }
    }

    func deleteFolder(_ id: String) async throws(CoreError) {
        try call("delete folder \(id)")
        for i in all.indices where all[i].folderID == id { all[i].deletedAt = .now }
        folders.removeAll { $0.id == id }
    }

    func restoreFolder(_ id: String) async throws(CoreError) {
        try call("restore folder \(id)")
    }

    func heard(_ event: Event) {}
}
#endif
