import Foundation

/// One launcher row: where it goes or what it does.
struct LauncherEntry: Identifiable, Equatable {
    enum Group: Int, CaseIterable, Comparable {
        case goTo, act, sessions, projects, hosts, lore

        var title: String {
            switch self {
            case .goTo: "Go to"
            case .act: "Do"
            case .sessions: "AI Sessions"
            case .projects: "Projects"
            case .hosts: "Hosts"
            case .lore: "Lore"
            }
        }

        static func < (a: Group, b: Group) -> Bool { a.rawValue < b.rawValue }
    }

    enum Target: Equatable {
        case route(Route)
        case action(ShellAction)
        case command(ShellShortcut)
    }

    let id: String
    let title: String
    let symbol: String
    let group: Group
    /// The shortcut that does the same, shown at the right ("⇧⌘P").
    let key: String
    /// Extra words that find it ("screen", "agent").
    let keywords: [String]
    let target: Target

    init(
        id: String, title: String, symbol: String, group: Group, key: String = "", keywords: [String] = [],
        target: Target
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.group = group
        self.key = key
        self.keywords = keywords
        self.target = target
    }
}

/// A ranked row and the letters of its title that matched (drawn bold).
struct LauncherRow: Identifiable, Equatable {
    let entry: LauncherEntry
    let matched: [Int]
    var score: Double = 0
    var id: String { entry.id }
}

enum Launcher {
    /// Everything the launcher offers right now, in group order: Go to · Do · AI Sessions · Projects · Hosts (Return
    /// connects).
    @MainActor static func entries(_ shell: ShellModel, query: String = "") -> [LauncherEntry] {
        var all = Route.allCases.map { route in
            LauncherEntry(
                id: "go.\(route.rawValue)", title: route.title, symbol: route.symbol, group: .goTo, key: route.key,
                keywords: ["screen", "open"], target: .route(route))
        }
        // What needs an answer first, then every command, with its keys: anything the app does is a few letters away.
        for ask in shell.asks ?? [] where ask.answerable {
            all.append(
                LauncherEntry(
                    id: "do.allow.\(ask.id)", title: "Allow once: \(ask.title)", symbol: "bubble.left", group: .act,
                    keywords: ["approve", "question", ask.detail], target: .action(.answer(id: ask.id, allow: true))))
        }
        for ask in shell.asks ?? [] {
            guard let decision = ask.decision else { continue }
            all.append(
                LauncherEntry(
                    id: "do.decide.\(decision)", title: "Answer: \(ask.title)", symbol: Route.decisions.symbol,
                    group: .act, keywords: ["decision", "decide", "waiting", ask.detail],
                    target: .action(.openDecision(id: decision))))
        }
        for command in ShellShortcut.allCases where command.route == nil && command != .goTo {
            all.append(
                LauncherEntry(
                    id: "do.\(command.rawValue)", title: command.title, symbol: command.symbol, group: .act,
                    key: command.keys, keywords: keywords[command] ?? [], target: .command(command)))
        }
        for session in shell.running ?? [] {
            all.append(
                LauncherEntry(
                    id: "session.\(session.id)", title: session.title, symbol: Route.sessions.symbol,
                    group: .sessions, keywords: [session.detail], target: .route(.sessions)))
        }
        for project in shell.projects ?? [] {
            all.append(
                LauncherEntry(
                    id: "project.\(project.id)", title: project.title, symbol: Route.projects.symbol,
                    group: .projects, keywords: [project.detail], target: .route(.projects)))
        }
        for host in shell.hosts ?? [] {
            all.append(
                LauncherEntry(
                    id: "host.\(host.id)", title: host.title, symbol: Route.hosts.symbol, group: .hosts,
                    keywords: ["ssh", "connect", host.detail], target: .action(.connectHost(id: host.id))))
        }
        all += lore(query)
        return all
    }

    /// Lore from anywhere: New Note, Today's Note, All Notes, and a full-text search for what was typed.
    private static func lore(_ query: String) -> [LauncherEntry] {
        let words = ["lore", "notes"]
        var rows = [
            LauncherEntry(
                id: "lore.new", title: "New Note", symbol: "plus", group: .lore, keywords: words,
                target: .action(.lore(.newNote))),
            LauncherEntry(
                id: "lore.today", title: "Today’s Note", symbol: LoreSymbol.today, group: .lore,
                keywords: words + ["daily"], target: .action(.lore(.today))),
            LauncherEntry(
                id: "lore.all", title: "All Notes", symbol: LoreSymbol.all, group: .lore, keywords: words,
                target: .action(.lore(.allNotes))),
        ]
        let typed = query.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty {
            rows.append(
                LauncherEntry(
                    id: "lore.search", title: "Search notes for “\(typed)”", symbol: "magnifyingglass", group: .lore,
                    keywords: [typed], target: .action(.lore(.search(typed)))))
        }
        return rows
    }

    /// Extra words that find a command.
    private static let keywords: [ShellShortcut: [String]] = [
        .newSession: ["start", "agent", "run"], .newSessionAdvanced: ["start", "agent", "options"],
        .addMachine: ["runner", "join", "install"], .addHost: ["ssh", "server", "connect"],
        .newTerminal: ["shell", "console", "zsh", "bash"], .newTerminalAdvanced: ["shell", "console", "folder"],
        .newProject: ["repository", "repo", "create"],
        .keyboardShortcuts: ["keys", "help"], .away: ["back", "idle", "leave", "permissions"],
        .showNotifications: ["bell", "asks", "questions"],
        .fullScreen: ["zoom", "maximize"], .overview: ["all", "screens", "mission"],
        .cycleWidth: ["resize", "size"], .stackWindow: ["split", "vertical"], .unstackWindow: ["split", "column"],
    ]

    /// Empty query: every entry in group order. Otherwise only the hits; the group holding the best hit leads, and
    /// inside a group the better score first, so the first row is always the best hit.
    static func rank(_ entries: [LauncherEntry], query: String) -> [LauncherRow] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if words.isEmpty {
            return entries.sorted { $0.group < $1.group }.map { LauncherRow(entry: $0, matched: []) }
        }
        var hits: [LauncherRow] = []
        for e in entries {
            var total = 0.0
            var at: [Int] = []
            var ok = true
            for w in words {
                if let m = Fuzzy.score(e.title, w) {
                    total += m.score
                    at += m.at
                } else if let m = Fuzzy.score(e.keywords.joined(separator: " "), w) {
                    total += m.score * 0.5
                } else {
                    ok = false
                    break
                }
            }
            if ok { hits.append(LauncherRow(entry: e, matched: at, score: total)) }
        }
        var best: [LauncherEntry.Group: Double] = [:]
        for h in hits { best[h.entry.group] = max(best[h.entry.group] ?? -.infinity, h.score) }
        return hits.sorted { a, b in
            let ga = a.entry.group
            let gb = b.entry.group
            let (sa, sb) = (best[ga, default: 0], best[gb, default: 0])
            if ga != gb { return sa != sb ? sa > sb : ga < gb }
            return a.score > b.score
        }
    }
}

/// Fuzzy ranking, ported from the old app's launcher (`LauncherModel.swift`, from the prototype's `shell-glance.js`):
/// word starts beat prefixes beat substrings beat scattered letters. "trm" finds Terminals, "ns" finds New AI Session.
enum Fuzzy {
    static func score(_ text: String, _ query: String) -> (score: Double, at: [Int])? {
        let t = Array(text.lowercased())
        let q = Array(query.lowercased())
        guard !q.isEmpty else { return (0, []) }
        func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
        let starts = t.indices.filter { k in isWordChar(t[k]) && (k == 0 || !isWordChar(t[k - 1])) }
        if q.count > 1 && q.count <= starts.count {
            for o in 0...(starts.count - q.count) where q.indices.allSatisfy({ t[starts[o + $0]] == q[$0] }) {
                return (75 - Double(o) * 2, (0..<q.count).map { starts[o + $0] })
            }
            var pick: [Int] = []
            var si = 0
            for ch in q {
                while si < starts.count && t[starts[si]] != ch { si += 1 }
                if si == starts.count { break }
                pick.append(starts[si])
                si += 1
            }
            if pick.count == q.count { return (65 - ((pick[0] > 0) ? 4 : 0), pick) }
        }
        if let sub = find(q, in: t) {
            let base: Double = sub == 0 ? 70 : (isWordChar(t[sub - 1]) ? 25 : 60)
            return (base - Double(sub) * 0.2, Array(sub..<(sub + q.count)))
        }
        var pos = 0
        var s: Double = 0
        var at: [Int] = []
        for ch in q {
            var f = -1
            var k = pos
            while k < t.count {
                if t[k] == ch && (k == 0 || !isWordChar(t[k - 1])) {
                    f = k
                    break
                }
                k += 1
            }
            if f == -1 { f = t[pos...].firstIndex(of: ch) ?? -1 }
            if f == -1 { return nil }
            s += (f == 0 || !isWordChar(t[f - 1])) ? 8 : (f == pos ? 4 : 1)
            at.append(f)
            pos = f + 1
        }
        return (s, at)
    }

    private static func find(_ q: [Character], in t: [Character]) -> Int? {
        guard q.count <= t.count else { return nil }
        return (0...(t.count - q.count)).first { Array(t[$0..<($0 + q.count)]) == q }
    }
}
