import Foundation

/// Text typed in Lore and not yet saved in Core, one note per file: what "Saved on this Mac" means. Each edit is written
/// at once (atomically) to `Application Support/Ainkrad/Lore/pending/<id>.json`, read back at launch, and removed once
/// Core has it.
struct PendingStore: Sendable {
    /// One note's unsaved text: the body, the version it was edited from, and that version's text (the merge base).
    struct Entry: Codable, Equatable, Sendable {
        var id: String
        var body: String
        var base: Int
        var baseBody: String
        var editedAt: Date
    }

    let folder: URL?

    /// The app's own folder; nil keeps nothing on disk (a preview).
    static var standard: PendingStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return PendingStore(folder: support?.appending(path: "Ainkrad/Lore/pending", directoryHint: .isDirectory))
    }

    private func file(_ id: String) -> URL? {
        // Ids are Core's (`not_…`); anything else that can't name a file is kept by its hex.
        let safe =
            id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
            ? id : Data(id.utf8).map { String(format: "%02x", $0) }.joined()
        return folder?.appending(path: "\(safe).json")
    }

    /// Writes one entry; a failure is returned, never thrown away (the caller says the text isn't kept).
    @discardableResult func write(_ entry: Entry) -> Bool {
        guard let folder, let url = file(entry.id) else { return true }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func remove(_ id: String) {
        guard let url = file(id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Every entry kept, by note id; a file that can't be read is left in place for a person to find.
    func load() -> [String: Entry] {
        guard let folder,
            let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [:] }
        var out: [String: Entry] = [:]
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), let entry = try? JSONDecoder().decode(Entry.self, from: data)
            else { continue }
            out[entry.id] = entry
        }
        return out
    }
}
