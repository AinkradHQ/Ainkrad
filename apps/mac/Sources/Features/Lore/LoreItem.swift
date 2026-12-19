import AinkradEditor
import Foundation

/// One note as Lore lists it: its title, a preview, its checklist and link counts, its folder, and the version Core last
/// gave it (a save sends it back as `base_version`). Lists carry no body; `body` is there once the note was opened.
struct NoteItem: Identifiable, Equatable, Sendable {
    struct Tasks: Equatable, Sendable {
        var done: Int
        var total: Int
    }

    let id: String
    var folderID: String?
    var title: String
    var preview: String
    var pinned = false
    var version = 1
    var wordCount = 0
    var tasks: Tasks?
    var linkedCount = 0
    /// Only a today note's: its day, `yyyy-MM-dd`.
    var day: String?
    var updatedBy: String?
    var createdAt = Date.now
    var updatedAt = Date.now
    var deletedAt: Date?
    /// Markdown; the first `# ` line is the title. Nil in a list.
    var body: String?

    /// A note made from its body, as the preview and the tests write one: the counts are worked out from it.
    init(
        id: String, folderID: String?, body: String, pinned: Bool = false, version: Int = 1, linkedCount: Int = 0,
        day: String? = nil, updatedBy: String? = nil, updatedAt: Date = .now, deletedAt: Date? = nil
    ) {
        self.id = id
        self.folderID = folderID
        self.title = LoreMarkdown.saveTitle(body) ?? "Untitled"
        self.preview = LoreMarkdown.preview(body, lines: 3).joined(separator: " ")
        self.pinned = pinned
        self.version = version
        self.wordCount = LoreMarkdown.wordCount(body)
        let tasks = LoreMarkdown.checklist(body)
        self.tasks = tasks.total > 0 ? Tasks(done: tasks.done, total: tasks.total) : nil
        self.linkedCount = linkedCount
        self.day = day
        self.updatedBy = updatedBy
        self.createdAt = updatedAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.body = body
    }

    init(
        id: String, folderID: String?, title: String, preview: String, pinned: Bool, version: Int, wordCount: Int,
        tasks: Tasks?, linkedCount: Int, day: String?, updatedBy: String?, createdAt: Date, updatedAt: Date,
        deletedAt: Date?, body: String?
    ) {
        self.id = id
        self.folderID = folderID
        self.title = title
        self.preview = preview
        self.pinned = pinned
        self.version = version
        self.wordCount = wordCount
        self.tasks = tasks
        self.linkedCount = linkedCount
        self.day = day
        self.updatedBy = updatedBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.body = body
    }

    var isToday: Bool { day != nil }
}

/// A folder: one level, in the person's order. Daily (today's notes) and Templates (the notes New Note starts from) are
/// folders like any other, known by their kind; they can be renamed, never deleted.
struct NoteFolder: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case daily, templates }

    let id: String
    var name: String
    var kind: Kind?
    var position: Int
    var noteCount = 0

    var isDaily: Bool { kind == .daily }
    var isTemplates: Bool { kind == .templates }
    var symbol: String { isDaily ? LoreSymbol.today : isTemplates ? LoreSymbol.template : "folder" }
}

/// One saved version of a note, every save kept in Core: when, from which device, and how many words it changed.
struct NoteVersion: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case created, edited, merged, restored }
    let n: Int
    var kind: Kind = .edited
    var at: Date
    var device: String
    var wordsAdded: Int
    var wordsRemoved: Int
    var id: Int { n }
}

/// A search hit: the note and the line that matched, its matched words as character ranges.
struct NoteHit: Identifiable, Equatable, Sendable {
    let note: NoteItem
    var snippet: String
    var marks: [Range<Int>]
    var id: String { note.id }
}

/// A note that links here (or mentions this note's title without a link), with the line that does.
struct Backlink: Identifiable, Equatable, Sendable {
    let note: NoteItem
    var line: String
    var marks: [Range<Int>] = []
    var id: String { note.id }
}

/// What a save came back with: saved (with its body), merged with another device's change on its own, or a same-line
/// overlap to decide.
enum SaveOutcome: Equatable, Sendable {
    case saved(NoteItem)
    case merged(NoteItem, Merge)
    case conflict(NoteConflict)

    /// Another device's change that Core merged in: who, when, how many lines, under which heading, and its version.
    struct Merge: Equatable, Sendable {
        var device: String
        var at: Date
        var lines: Int
        var heading: String?
        var version: Int
    }
}

/// Both devices changed the same line: Core keeps its text (`theirs`, at `version`) and this Mac keeps `mine`.
struct NoteConflict: Equatable, Sendable, Identifiable {
    let noteID: String
    var mine: String
    var theirs: String
    var device: String
    var at: Date
    var version: Int
    var id: String { noteID }

    /// The first line each side changed, for the sheet.
    var lines: (mine: String, theirs: String) {
        let a = mine.components(separatedBy: "\n")
        let b = theirs.components(separatedBy: "\n")
        let start = zip(a, b).prefix { $0 == $1 }.count
        let mineLine = a.indices.contains(start) ? a[start] : ""
        let theirLine = b.indices.contains(start) ? b[start] : ""
        return (mineLine, theirLine)
    }

    /// Keep Both: every line of `theirs`, and after the differing line, this Mac's version of it too.
    var both: String {
        let a = mine.components(separatedBy: "\n")
        var b = theirs.components(separatedBy: "\n")
        let start = zip(a, b).prefix { $0 == $1 }.count
        if a.indices.contains(start) {
            b.insert(a[start], at: min(start + 1, b.count))
        }
        return b.joined(separator: "\n")
    }
}

/// Lore's words and symbols, one place.
enum LoreWords {
    static let daily = "Daily"
    static let templates = "Templates"
    static let topLevel = "Notes (top level)"

    /// "Saturday 19 December": the today note's title.
    static func todayTitle(_ date: Date = .now) -> String {
        let weekday = date.formatted(.dateTime.weekday(.wide))
        return "\(weekday) \(date.formatted(.dateTime.day())) \(date.formatted(.dateTime.month(.wide)))"
    }

    /// This Mac's date, `yyyy-MM-dd`, in its own time zone.
    static func day(_ date: Date = .now) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    static func notes(_ n: Int) -> String { n == 1 ? "1 note" : "\(n) notes" }
    static func words(_ n: Int) -> String { n == 1 ? "1 word" : "\(n) words" }

    /// "+9, −4 words", "+2 words", "Created".
    static func changed(_ v: NoteVersion, first: Bool) -> String {
        if first || v.kind == .created { return "Created" }
        switch (v.wordsAdded, v.wordsRemoved) {
        case (0, 0): return "No change"
        case (let a, 0): return "+\(a) words"
        case (0, let r): return "−\(r) words"
        case (let a, let r): return "+\(a), −\(r) words"
        }
    }

    /// When a note changed, for a card or a row: the time today, then Yesterday, a weekday, a date.
    static func when(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(.dateTime.hour().minute()) }
        switch RelativeAge.span(date, now: now, calendar: calendar) {
        case .yesterday: return "Yesterday"
        case .days: return date.formatted(.dateTime.weekday(.abbreviated))
        default: return date.formatted(.dateTime.day().month(.abbreviated))
        }
    }

    /// "Today 09:58", "Yesterday 18:40", "Thu 11:05": a version's time.
    static func versionTime(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let clock = date.formatted(.dateTime.hour().minute())
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(clock)" }
        return "\(when(date, now: now, calendar: calendar)) \(clock)"
    }
}

enum LoreSymbol {
    static let app = "book.closed"
    static let today = "calendar"
    static let template = "rectangle.split.2x1"
    static let note = "doc"
    static let pin = "pin"
    static let all = "square.grid.2x2"
    static let trash = "trash"
    static let drawer = "sidebar.left"
    static let outline = "list.bullet.indent"
    static let linked = "link"
    static let history = "clock.arrow.circlepath"
}
