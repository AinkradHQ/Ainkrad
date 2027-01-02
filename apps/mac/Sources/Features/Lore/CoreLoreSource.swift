import AinkradKit
import Foundation
import Observation

/// Lore from Core: the live note, Trash and folder stores (loaded once, then reloaded on each `note.*` and
/// `note_folder.*` event), and the calls of the contract's Lore routes. Each answer goes into its store at once, before
/// its event arrives.
@MainActor @Observable
final class CoreLoreSource: LoreSource, CoreSourced {
    @ObservationIgnored let stores: CoreStores
    @ObservationIgnored let core: () -> CoreConnection?

    init(stores: CoreStores, core: @escaping () -> CoreConnection?) {
        self.stores = stores
        self.core = core
    }

    var notes: [NoteItem] { stores.notes.records.map { NoteItem($0) } }
    var trash: [NoteItem] { stores.trashedNotes.records.map { NoteItem($0) } }
    var folders: [NoteFolder] { stores.noteFolders.records.map(NoteFolder.init) }
    var loaded: Bool { stores.notes.loaded }
    var reachable: Bool? { stores.reachable }

    /// A note Core answered with: into the live list at once (a trashed one leaves it).
    private func took(_ note: Note) -> NoteItem {
        if note.summary.deletedAt == nil { stores.notes.upsert(note.summary) }
        return NoteItem(note.summary, body: note.body)
    }

    func note(_ id: String) async throws(CoreError) -> NoteItem {
        let note = try await connection().note(id)
        return NoteItem(note.summary, body: note.body)
    }

    func today(template: String?) async throws(CoreError) -> NoteItem {
        // The person's own date: Core can't know their time zone.
        took(try await connection().todayNote(date: LoreWords.day(), template: template))
    }

    func create(title: String, folder: String?, template: String?) async throws(CoreError) -> NoteItem {
        // This Mac's date for a template's `{{date}}`: Core can't know the person's time zone.
        took(
            try await connection().createNote(
                title: title, folder: folder, template: template, date: template == nil ? nil : LoreWords.day()))
    }

    func save(_ id: String, body: String, baseVersion: Int) async throws(CoreError) -> SaveOutcome {
        let title = LoreModel.cleanTitle(LoreMarkdown.saveTitle(body) ?? "")
        let answer = try await connection().saveNote(
            id, title: title.isEmpty ? "Untitled" : title, body: body, base: baseVersion)
        if case .saved(let note) = answer, note.summary.deletedAt == nil { stores.notes.upsert(note.summary) }
        return Self.outcome(answer)
    }

    /// Core's answer to a save, in Lore's terms: saved, merged (who, when, how many lines, under which heading), or an
    /// overlap with Core's text and its regions.
    static func outcome(_ answer: NoteSaved) -> SaveOutcome {
        switch answer {
        case .saved(let note):
            let item = NoteItem(note.summary, body: note.body)
            guard let from = note.mergedFrom else { return .saved(item) }
            return .merged(
                item,
                SaveOutcome.Merge(
                    device: from.device, at: from.at, lines: from.lines, heading: from.section, version: from.version))
        case .overlap(let head, let regions, let title):
            return .conflict(
                Overlap(
                    theirs: head.body, version: head.summary.version,
                    device: head.summary.updatedBy ?? "another device",
                    at: head.summary.updatedAt,
                    regions: regions.map {
                        Overlap.Region(line: $0.line, base: $0.base, head: $0.head, yours: $0.yours)
                    },
                    title: title.map { Overlap.Titles(base: $0.base, head: $0.head, yours: $0.yours) }))
        }
    }

    func trash(_ id: String) async throws(CoreError) {
        // The list drops it at the reload its event brings; the model hides it until then. (A store removal would
        // also refuse the note back on Undo.)
        try await connection().trashNote(id)
    }

    func restore(_ id: String) async throws(CoreError) -> NoteItem {
        took(try await connection().restoreNote(id))
    }

    func deleteForever(_ id: String) async throws(CoreError) {
        try await connection().deleteNoteForever(id)
    }

    func emptyTrash() async throws(CoreError) {
        try await connection().emptyTrash()
    }

    func duplicate(_ id: String) async throws(CoreError) -> NoteItem {
        took(try await connection().duplicateNote(id))
    }

    func move(_ id: String, to folder: String?) async throws(CoreError) -> NoteItem {
        // No folder is sent as "" (a nil would leave the note where it is).
        took(try await connection().editNote(id, folder: folder ?? ""))
    }

    func pin(_ id: String, _ pinned: Bool) async throws(CoreError) -> NoteItem {
        took(try await connection().editNote(id, pinned: pinned))
    }

    func versions(of id: String) async throws(CoreError) -> [NoteVersion] {
        try await connection().noteVersions(id).map { v in
            NoteVersion(
                n: v.n, kind: NoteVersion.Kind(rawValue: v.kind.rawValue) ?? .edited, at: v.at, device: v.device,
                wordsAdded: v.wordsAdded, wordsRemoved: v.wordsRemoved, sessionID: v.sessionId)
        }
    }

    func body(of id: String, version n: Int) async throws(CoreError) -> String {
        try await connection().noteVersionBody(id, n)
    }

    func restore(_ id: String, version n: Int) async throws(CoreError) -> NoteItem {
        took(try await connection().restoreNoteVersion(id, n))
    }

    func search(_ query: String, titles: Bool, trash: Bool) async throws(CoreError) -> [NoteHit] {
        try await connection().searchNotes(query, titles: titles, trashed: trash).map(NoteHit.init)
    }

    func backlinks(of id: String) async throws(CoreError) -> (linked: [Backlink], mentions: [Backlink]) {
        let links = try await connection().noteLinks(id)
        return (links.linked.map(Backlink.init), links.mentioned.map(Backlink.init))
    }

    func createFolder(named name: String) async throws(CoreError) -> NoteFolder {
        let folder = try await connection().createNoteFolder(name)
        stores.noteFolders.upsert(folder)
        return NoteFolder(folder)
    }

    func renameFolder(_ id: String, to name: String) async throws(CoreError) {
        stores.noteFolders.upsert(try await connection().renameNoteFolder(id, name))
    }

    func deleteFolder(_ id: String) async throws(CoreError) {
        try await connection().deleteNoteFolder(id)
    }

    func restoreFolder(_ id: String) async throws(CoreError) {
        stores.noteFolders.upsert(try await connection().restoreNoteFolder(id))
    }

    func aiAccess() async throws(CoreError) -> Bool { try await connection().loreAIAccess() }

    func setAIAccess(_ on: Bool) async throws(CoreError) -> Bool { try await connection().setLoreAIAccess(on) }

}

extension NoteItem {
    init(_ s: NoteSummary, body: String? = nil) {
        self.init(
            id: s.id, folderID: s.folderId, title: s.title, preview: s.preview, pinned: s.pinned, version: s.version,
            wordCount: s.wordCount, tasks: s.tasks.map { Tasks(done: $0.done, total: $0.total) },
            linkedCount: s.linkedCount, day: s.day,
            updatedAt: s.updatedAt, deletedAt: s.deletedAt, body: body)
    }
}

extension NoteFolder {
    init(_ f: NoteFolderRecord) {
        self.init(
            id: f.id, name: f.name, kind: f.kind.flatMap { Kind(rawValue: $0.rawValue) }, position: f.position)
    }
}

extension NoteHit {
    init(_ hit: NoteHitRecord) {
        self.init(note: NoteItem(hit.note), snippet: hit.snippet, marks: hit.characterRanges)
    }
}

extension Backlink {
    init(_ hit: NoteHitRecord) {
        self.init(note: NoteItem(hit.note), line: hit.snippet, marks: hit.characterRanges)
    }
}
