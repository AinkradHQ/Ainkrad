import Foundation

/// Lore's records (contracts, tag Lore): notes (a summary in lists, with its body when opened), folders, versions and
/// search hits.
public typealias NoteSummary = Components.Schemas.NoteSummary
public typealias Note = Components.Schemas.Note
public typealias NoteFolderRecord = Components.Schemas.NoteFolder
public typealias NoteVersionRecord = Components.Schemas.NoteVersion
public typealias NoteHitRecord = Components.Schemas.NoteHit
public typealias MergedFrom = Components.Schemas.MergedFrom
/// Where both sides changed the same lines: `line` in head's body (from 1), and those lines at the base, now, and as sent.
public typealias OverlapRegion = Components.Schemas.NoteConflict.ConflictPayload.RegionsPayloadPayload
/// Two different renames from a stale base: the title at the base, now, and as sent.
public typealias TitleClash = Components.Schemas.NoteConflict.ConflictPayload.TitlePayload

extension NoteSummary: Identifiable {}
extension NoteFolderRecord: Identifiable {}

extension Note {
    public var id: String { value1.id }
    public var summary: NoteSummary { value1 }
    public var body: String { value2.body }
    public var mergedFrom: MergedFrom? { value2.mergedFrom }
}

extension NoteHitRecord {
    /// The matched words as character ranges into `snippet` (Core sends UTF-16 offsets).
    public var characterRanges: [Range<Int>] { Self.characters(snippet, ranges) }

    /// UTF-16 `[start, end)` pairs as `Character` offsets, so a view can mark them; a pair outside the text is dropped.
    public static func characters(_ text: String, _ pairs: [[Int]]) -> [Range<Int>] {
        let utf16 = text.utf16
        func offset(_ u: Int) -> Int? {
            guard u >= 0, u <= utf16.count else { return nil }
            let index = utf16.index(utf16.startIndex, offsetBy: u)
            guard let at = index.samePosition(in: text) ?? String.Index(index, within: text) else { return nil }
            return text.distance(from: text.startIndex, to: at)
        }
        return pairs.compactMap { pair in
            guard pair.count == 2, let lower = offset(pair[0]), let upper = offset(pair[1]), lower < upper else {
                return nil
            }
            return lower..<upper
        }
    }
}

/// What a save came back with: saved (maybe merged with another device's change), or both changed the same lines.
public enum NoteSaved: Sendable, Equatable {
    case saved(Note)
    /// Nothing was saved: Core's current note (`head`) and the overlapping regions. Resolve by saving the chosen text
    /// with `head`'s version as the base.
    /// `regions` is empty when only the title clashed (`title`).
    case overlap(head: Note, regions: [OverlapRegion], title: TitleClash? = nil)
}

extension LiveStore.Rules where Record == NoteSummary {
    /// Live notes, the most recently changed first. Events carry no summary, so `CoreStores` reloads on a `note.*`.
    public static var notes: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listNotes(query: .init(limit: 5000)).ok.body.json }
            },
            upserts: [], version: \.updatedAt, order: { $0.updatedAt > $1.updatedAt })
    }

    /// Notes in Trash, the most recently deleted first.
    public static var trashedNotes: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call {
                    try await $0.listNotes(query: .init(trashed: true, limit: 5000)).ok.body.json
                }
            },
            upserts: [], version: \.updatedAt,
            order: { ($0.deletedAt ?? $0.updatedAt) > ($1.deletedAt ?? $1.updatedAt) })
    }
}

extension LiveStore.Rules where Record == NoteFolderRecord {
    /// Folders by position.
    public static var noteFolders: Self {
        .init(
            load: { connection throws(CoreError) in
                try await connection.call { try await $0.listNoteFolders().ok.body.json }
            },
            upserts: [], version: \.createdAt, order: { $0.position < $1.position })
    }
}

/// Lore's routes as plain calls; the stores keep the lists.
extension CoreConnection {
    public func note(_ id: String) async throws(CoreError) -> Note {
        try await call { try await $0.getNote(path: .init(id: id)).ok.body.json }
    }

    /// Today's note for the person's own `date` (`yyyy-MM-dd`), made from `template` (or Daily) when missing.
    public func todayNote(date: String, template: String? = nil) async throws(CoreError) -> Note {
        try await call {
            try await $0.getTodayNote(query: .init(date: date, templateId: template)).ok.body.json
        }
    }

    /// A new note; `date` (`yyyy-MM-dd`, this computer's) fills a template's `{{date}}`.
    public func createNote(title: String?, folder: String?, template: String?, date: String? = nil)
        async throws(CoreError) -> Note
    {
        let body = Components.Schemas.NewNote(title: title, folderId: folder, templateId: template, date: date)
        return try await call { try await $0.createNote(body: .json(body)).created.body.json }
    }

    /// Saves `body` against `base`; the title is the body's first heading.
    public func saveNote(_ id: String, title: String, body: String, base: Int) async throws(CoreError) -> NoteSaved {
        let edit = Components.Schemas.EditNote(baseVersion: base, title: title, body: body)
        return try await call {
            switch try await $0.updateNote(path: .init(id: id), body: .json(edit)) {
            case .ok(let ok): return .saved(try ok.body.json)
            case .conflict(let conflict):
                let answer = try conflict.body.json.conflict
                return .overlap(head: answer.head, regions: answer.regions, title: answer.title)
            case let other: return .saved(try other.ok.body.json)
            }
        }
    }

    /// Moves or pins a note; `folder: ""` takes it out of every folder (Notes), nil leaves it where it is.
    public func editNote(_ id: String, folder: String? = nil, pinned: Bool? = nil) async throws(CoreError) -> Note {
        let edit = Components.Schemas.EditNote(folderId: folder, pinned: pinned)
        return try await call { try await $0.updateNote(path: .init(id: id), body: .json(edit)).ok.body.json }
    }

    public func trashNote(_ id: String) async throws(CoreError) {
        _ = try await call { try await $0.trashNote(path: .init(id: id)).noContent }
    }

    public func restoreNote(_ id: String) async throws(CoreError) -> Note {
        try await call { try await $0.restoreNote(path: .init(id: id)).ok.body.json }
    }

    public func deleteNoteForever(_ id: String) async throws(CoreError) {
        _ = try await call { try await $0.deleteNoteForever(path: .init(id: id)).noContent }
    }

    public func emptyTrash() async throws(CoreError) {
        _ = try await call { try await $0.emptyTrash().ok }
    }

    public func duplicateNote(_ id: String) async throws(CoreError) -> Note {
        try await call { try await $0.duplicateNote(path: .init(id: id)).created.body.json }
    }

    public func noteVersions(_ id: String) async throws(CoreError) -> [NoteVersionRecord] {
        try await call { try await $0.listNoteVersions(path: .init(id: id)).ok.body.json }
    }

    public func noteVersionBody(_ id: String, _ n: Int) async throws(CoreError) -> String {
        try await call { try await $0.getNoteVersion(path: .init(id: id, n: n)).ok.body.json.value2.body }
    }

    public func restoreNoteVersion(_ id: String, _ n: Int) async throws(CoreError) -> Note {
        try await call { try await $0.restoreNoteVersion(path: .init(id: id, n: n)).ok.body.json }
    }

    public func searchNotes(_ q: String, titles: Bool = false, trashed: Bool = false) async throws(CoreError)
        -> [NoteHitRecord]
    {
        try await call {
            try await $0.searchNotes(query: .init(q: String(q.prefix(200)), titles: titles, trashed: trashed)).ok
                .body.json
        }
    }

    public func noteLinks(_ id: String) async throws(CoreError) -> (
        linked: [NoteHitRecord], mentioned: [NoteHitRecord]
    ) {
        let links = try await call { try await $0.getNoteLinks(path: .init(id: id)).ok.body.json }
        return (links.linked, links.mentioned)
    }

    public func createNoteFolder(_ name: String) async throws(CoreError) -> NoteFolderRecord {
        try await call { try await $0.createNoteFolder(body: .json(.init(name: name))).created.body.json }
    }

    public func renameNoteFolder(_ id: String, _ name: String) async throws(CoreError) -> NoteFolderRecord {
        try await call {
            try await $0.updateNoteFolder(path: .init(id: id), body: .json(.init(name: name))).ok.body.json
        }
    }

    public func deleteNoteFolder(_ id: String) async throws(CoreError) {
        _ = try await call { try await $0.deleteNoteFolder(path: .init(id: id)).noContent }
    }

    /// Whether AI Sessions may search, read and write notes (Settings → Apps → Lore).
    public func loreAIAccess() async throws(CoreError) -> Bool {
        try await call { try await $0.getLoreSettings().ok.body.json.aiAccess }
    }

    /// Turns AI Sessions' notes tools on or off; Core answers with the setting as it now is.
    public func setLoreAIAccess(_ on: Bool) async throws(CoreError) -> Bool {
        try await call { try await $0.updateLoreSettings(body: .json(.init(aiAccess: on))).ok.body.json.aiAccess }
    }

    public func restoreNoteFolder(_ id: String) async throws(CoreError) -> NoteFolderRecord {
        try await call { try await $0.restoreNoteFolder(path: .init(id: id)).ok.body.json }
    }
}
