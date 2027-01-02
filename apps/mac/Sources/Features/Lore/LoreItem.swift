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
    var updatedAt = Date.now
    var deletedAt: Date?
    /// Markdown; the first `# ` line is the title. Nil in a list.
    var body: String?

    /// A note made from its body, as the preview and the tests write one: the counts are worked out from it.
    init(
        id: String, folderID: String?, body: String, pinned: Bool = false, version: Int = 1, linkedCount: Int = 0,
        day: String? = nil, updatedAt: Date = .now, deletedAt: Date? = nil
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
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.body = body
    }

    init(
        id: String, folderID: String?, title: String, preview: String, pinned: Bool, version: Int, wordCount: Int,
        tasks: Tasks?, linkedCount: Int, day: String?, updatedAt: Date,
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
    /// The AI Session that saved it; nil for a person's save.
    var sessionID: String?
    var id: Int { n }

    /// A gap this long between two saves is a pause in the typing.
    static let pause: TimeInterval = 120

    /// History's rows from Core's versions (newest first, one per autosave): a run of saves by the same writer with no
    /// pause between them is one row, the newest, with the run's words. Core keeps every version, because a save from
    /// an older one is merged against it.
    static func grouped(_ versions: [NoteVersion]) -> [NoteVersion] {
        var rows: [NoteVersion] = []
        var earliest = Date.distantPast
        for version in versions {
            if let row = rows.last, row.kind == .edited, version.kind == .edited, row.device == version.device,
                row.sessionID == version.sessionID, earliest.timeIntervalSince(version.at) < pause
            {
                rows[rows.count - 1].wordsAdded += version.wordsAdded
                rows[rows.count - 1].wordsRemoved += version.wordsRemoved
            } else {
                rows.append(version)
            }
            earliest = version.at
        }
        return rows
    }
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
    case conflict(Overlap)

    /// Another device's change that Core merged in: who, when, how many lines, under which heading, and its version.
    struct Merge: Equatable, Sendable {
        var device: String
        var at: Date
        var lines: Int
        var heading: String?
        var version: Int
    }
}

/// Core's answer to a save whose lines overlap another device's (a 409 with a conflict): its current text and version,
/// who saved it, and where both changed the same lines (`regions`, line numbers in `theirs` from 1). Nothing was saved.
struct Overlap: Equatable, Sendable {
    struct Region: Equatable, Sendable {
        var line: Int
        var base: String
        var head: String
        var yours: String
    }

    /// Two different renames from a stale base: the title at the base, Core's now, and this Mac's.
    struct Titles: Equatable, Sendable {
        var base: String
        var head: String
        var yours: String
    }

    var theirs: String
    var version: Int
    var device: String
    var at: Date
    var regions: [Region] = []
    /// Set when the titles clashed; `regions` is empty when only they did.
    var title: Titles?

    /// A side changed past what Core diffs (2,000 line edits): one region at line 1 with all three texts empty, the
    /// only region ever sent so. The choice is between whole notes: Core's (`theirs`) and this Mac's; the empty texts
    /// are never content.
    var wholeNote: Bool {
        guard regions.count == 1, let region = regions.first, region.line == 1 else { return false }
        return region.base.isEmpty && region.head.isEmpty && region.yours.isEmpty
    }
}

/// An overlap on one note, with the text this Mac edited from (`base`): the sheet's choices are built from the page's
/// text *now* (keystrokes after the send included), merged line by line with Core's, every other edit of this Mac kept.
struct NoteConflict: Equatable, Sendable, Identifiable {
    let noteID: String
    /// The note's text at the version this Mac edited from.
    var base: String
    var overlap: Overlap
    var id: String { noteID }

    func pieces(_ current: String) -> [LineMerge.Piece] {
        LineMerge.merge(base: base, ours: current, theirs: overlap.theirs)
    }

    /// The lines each side wrote where they overlap, for the sheet: from the merge of the page now, else Core's first
    /// region, else the first line that differs.
    func lines(_ current: String) -> (mine: String, theirs: String) {
        if overlap.wholeNote { return (current, overlap.theirs) }
        for case .conflict(let ours, let theirs) in pieces(current) {
            return (ours.joined(separator: "\n"), theirs.joined(separator: "\n"))
        }
        if let region = overlap.regions.first {
            return (Self.trimmed(region.yours), Self.trimmed(region.head))
        }
        if let title = overlap.title { return (title.yours, title.head) }
        let a = LineMerge.lines(current)
        let b = LineMerge.lines(overlap.theirs)
        let at = zip(a, b).prefix { $0 == $1 }.count
        return (a.indices.contains(at) ? a[at] : "", b.indices.contains(at) ? b[at] : "")
    }

    /// The note after picking: the overlapping lines kept as asked (Keep Selected: this Mac's or Core's; Keep Both:
    /// Core's, then this Mac's), and everything else either side changed.
    func resolved(_ current: String, keep: LineMerge.Keep) -> String {
        if overlap.wholeNote {
            switch keep {
            case .ours: return current
            case .theirs: return overlap.theirs
            case .both: return overlap.theirs + (overlap.theirs.hasSuffix("\n") ? "\n" : "\n\n") + current
            }
        }
        let merged = LineMerge.text(pieces(current), keep: keep) ?? current
        guard let title = overlap.title else { return merged }
        // The title is the note's first heading: the one picked goes there (Keep Both: Core's, with this Mac's after).
        let picked = keep == .ours ? title.yours : keep == .theirs ? title.head : "\(title.head) · \(title.yours)"
        return Self.retitled(merged, picked)
    }

    /// The text with its first `# ` line naming `title`, or the title added on top when it has none.
    static func retitled(_ text: String, _ title: String) -> String {
        var lines = LineMerge.lines(text)
        if let at = lines.firstIndex(where: { $0.hasPrefix("# ") }) {
            lines[at] = "# \(title)"
            return lines.joined(separator: "\n")
        }
        return "# \(title)\n" + text
    }

    private static func trimmed(_ lines: String) -> String {
        lines.hasSuffix("\n") ? String(lines.dropLast()) : lines
    }
}

/// Lore's words and symbols, one place.
enum LoreWords {
    static let daily = "Daily"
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
    static func folders(_ n: Int) -> String { n == 1 ? "1 folder" : "\(n) folders" }
    static func words(_ n: Int) -> String { n == 1 ? "1 word" : "\(n) words" }
    /// "Couldn't save"'s hover when Core refused the save or it overlaps: nothing tries again on its own.
    static let refused = "Core didn’t take this save, so Lore won’t try again on its own. Click to try now."

    /// "+9, −4 words", "+2 words", "+1 word", "Created".
    static func changed(_ v: NoteVersion, first: Bool) -> String {
        if first || v.kind == .created { return "Created" }
        switch (v.wordsAdded, v.wordsRemoved) {
        case (0, 0): return "No change"
        case (let a, 0): return "+" + words(a)
        case (0, let r): return "−" + words(r)
        case (let a, let r): return "+\(a), −" + words(r)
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
