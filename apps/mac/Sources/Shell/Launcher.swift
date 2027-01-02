import AinkradKit
import Foundation

/// One launcher row: where it goes or what it does.
struct LauncherEntry: Identifiable, Equatable {
    enum Group: Int, CaseIterable, Comparable {
        case goTo, act, sessions, projects, hosts, terminals, lore, brain

        var title: String {
            switch self {
            case .goTo: "Go to"
            case .act: "Do"
            case .sessions: "AI Sessions"
            case .projects: "Projects"
            case .hosts: "Hosts"
            case .terminals: "Terminals"
            case .lore: "Lore"
            case .brain: "Brain"
            }
        }

        static func < (a: Group, b: Group) -> Bool { a.rawValue < b.rawValue }
    }

    enum Target: Equatable {
        case route(Route)
        case action(ShellAction)
        case command(ShellShortcut)
        case terminal(String)
        case project(String)
        case memory(String, project: String?)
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
    /// A waiting command in full, shown while its Allow or Deny row is selected.
    let ask: String?
    /// A quiet fact at the right that tells rows with one title apart ("Done · 3 h").
    let trailing: String

    init(
        id: String, title: String, symbol: String, group: Group, key: String = "", keywords: [String] = [],
        target: Target, ask: String? = nil, trailing: String = ""
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.group = group
        self.key = key
        self.keywords = keywords
        self.target = target
        self.ask = ask
        self.trailing = trailing
    }

    /// An Allow or Deny row.
    var answers: Bool { if case .action(.answer) = target { true } else { false } }

    /// A note or a memory: whole sentences, where initials and scattered letters fit almost anything.
    var prose: Bool {
        switch target {
        case .memory, .action(.lore(.open)): true
        default: false
        }
    }
}

/// A ranked row and the letters of its title that matched (drawn bold).
struct LauncherRow: Identifiable, Equatable {
    let entry: LauncherEntry
    let matched: [Int]
    var score: Double = 0
    /// Only scattered letters matched: it shows when nothing fits better.
    var loose = false
    var id: String { entry.id }
}

enum Launcher {
    /// Everything the launcher offers right now, in group order: Go to · Do · AI Sessions · Projects · Hosts (Return
    /// connects) · Terminals · Lore · Brain. Once something is typed, `stores` adds every AI Session, repo, terminal,
    /// note and memory by name.
    @MainActor static func entries(
        _ shell: ShellModel, stores: CoreStores? = nil, query: String = "", now: Date = .now
    ) -> [LauncherEntry] {
        let typed = !query.trimmingCharacters(in: .whitespaces).isEmpty
        var all = Route.allCases.map { route in
            LauncherEntry(
                id: "go.\(route.rawValue)", title: route.title, symbol: route.symbol, group: .goTo, key: route.key,
                keywords: ["screen", "open"], target: .route(route))
        }
        // What needs an answer first, then every command, with its keys: anything the app does is a few letters away.
        for row in shell.asks ?? [] {
            // All from the session's own record: the bell's row follows it a task later.
            guard let session = stores?.sessions[row.id], session.answersInPlace, let command = session.askInFull,
                let request = session.pendingAsk?.askId
            else { continue }
            for allow in [true, false] where asks(query, for: session.title, allow: allow) {
                all.append(
                    LauncherEntry(
                        id: "do.\(allow ? "allow" : "deny").\(row.id).\(request)",
                        title: "\(allow ? "Allow once" : "Deny"): \(session.title)",
                        symbol: allow ? "bubble.left" : "xmark", group: .act, keywords: verbs(allow: allow) + ["once"],
                        target: .action(.answer(id: row.id, ask: request, allow: allow)), ask: command))
            }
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
                    key: command.keys,
                    // "Window" still finds the tile commands: the Mac's word for them.
                    keywords: (keywords[command] ?? []) + (command.group == .windows ? ["window"] : []),
                    target: .command(command)))
        }
        if let stores, typed {
            all += stores.sessions.records.map { session in
                // Two AI Sessions with one name looked the same here (2027-01-02 walk): its state and age, as its
                // row in AI Sessions says them.
                sessionEntry(
                    session.id, session.title, detail: stores.projects[session.projectId]?.name ?? "",
                    trailing: "\(session.phaseLabel) · \(RelativeAge.short(session.updatedAt, now: now))")
            }
        } else {
            all += (shell.running ?? []).map { sessionEntry($0.id, $0.title, detail: $0.detail) }
        }
        for project in shell.projects ?? [] {
            all.append(
                LauncherEntry(
                    id: "project.\(project.id)", title: project.title, symbol: Route.projects.symbol,
                    group: .projects, keywords: [project.detail], target: .project(project.id)))
        }
        for host in shell.hosts ?? [] {
            all.append(
                LauncherEntry(
                    id: "host.\(host.id)", title: host.title, symbol: Route.hosts.symbol, group: .hosts,
                    keywords: ["ssh", "connect", host.detail], target: .action(.connectHost(id: host.id))))
        }
        if let stores, typed { all += named(stores) }
        all += lore(query)
        return all
    }

    private static func sessionEntry(_ id: String, _ title: String, detail: String, trailing: String = "")
        -> LauncherEntry
    {
        LauncherEntry(
            id: "session.\(id)", title: title, symbol: Route.sessions.symbol, group: .sessions, keywords: [detail],
            target: .action(.openSession(id: id)), trailing: trailing)
    }

    /// Repos, running terminals, notes and memories, each found by its name.
    @MainActor private static func named(_ stores: CoreStores) -> [LauncherEntry] {
        var rows = stores.projects.records.flatMap { project in
            project.repoList.map { repo in
                LauncherEntry(
                    id: "repo.\(project.id).\(repo.id)", title: Project.fullName(repo.repoUrl), symbol: "shippingbox",
                    group: .projects, keywords: [project.name], target: .project(project.id))
            }
        }
        rows += stores.terminals.records.filter { $0.state != .ended }.map { terminal in
            LauncherEntry(
                id: "terminal.\(terminal.id)", title: stores.terminalLines.title(terminal.id) ?? terminal.title,
                symbol: Route.terminals.symbol, group: .terminals,
                keywords: [terminal.path, stores.runners[terminal.runnerId]?.name].compactMap { $0 },
                target: .terminal(terminal.id))
        }
        rows += stores.notes.records.map { note in
            LauncherEntry(
                id: "note.\(note.id)", title: note.title, symbol: Route.lore.symbol, group: .lore,
                target: .action(.lore(.open(note.id))))
        }
        rows += stores.memories.records.map { memory in
            LauncherEntry(
                id: "memory.\(memory.id)", title: memory.body, symbol: Route.brain.symbol, group: .brain,
                keywords: [memory.why ?? ""], target: .memory(memory.id, project: memory.projectId))
        }
        return rows
    }

    /// The words that ask for each answer. Neither is offered for the other's.
    private static func verbs(allow: Bool) -> [String] { allow ? ["allow", "approve"] : ["deny"] }

    /// A waiting command is answered from here only when asked for: a whole verb of that answer, with any other words
    /// naming its AI Session, or the session's full title. Less than that ("all" on the way to "All Notes", "port")
    /// listed "Allow once", one Return from approving a command nobody had read (2027-01-01 walk).
    static func asks(_ query: String, for session: String, allow: Bool) -> Bool {
        let split = { (text: String) in text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let name = split(session)
        let words = split(query)
        if !name.isEmpty && words == name { return true }
        let verbs = verbs(allow: allow)
        let known = { (word: String) in
            verbs.contains(word) || word == "once" || name.contains { $0.hasPrefix(word) }
        }
        return words.contains(where: verbs.contains) && words.allSatisfy(known)
    }

    /// The selected row: the picked entry while it is listed, else the first row that answers nothing. An Allow or
    /// Deny is never selected for the person.
    static func selection(_ rows: [LauncherRow], picked: String?) -> Int? {
        rows.firstIndex { $0.id == picked } ?? rows.firstIndex { !$0.entry.answers }
    }

    /// What the pointer moving onto a row selects: never an Allow or Deny, which would put it under Return.
    static func hover(_ entry: LauncherEntry, picked: String?) -> String? { entry.answers ? picked : entry.id }

    enum Press: Equatable {
        case run, select, ignore
        /// The command isn't on screen whole: read it in its AI Session.
        case open(session: String)
    }

    /// How far down the window the launcher starts, as a share of its height.
    static let topInset: CGFloat = 0.12

    /// A command is on screen whole when its text fits the box and the box ends inside the window (`bottom` and `room`
    /// are both measured from the launcher's top).
    static func shownWhole(text: CGFloat, box: CGFloat, bottom: CGFloat, room: CGFloat) -> Bool {
        text <= box && bottom <= room
    }

    /// What Return or a click, `pickedFor` seconds after the row was selected, does. An Allow or Deny answers only
    /// once selected, with its command whole in the box.
    static func press(
        _ entry: LauncherEntry, selected: Bool, shownWhole: Bool, pickedFor: TimeInterval
    ) -> Press {
        guard case .action(.answer(let session, _, _)) = entry.target else { return .run }
        guard selected else { return .select }
        if pickedFor < Settle.time { return .ignore }
        return shownWhole ? .run : .open(session: session)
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
        .fullScreen: ["full", "screen", "zoom", "maximize"], .overview: ["all", "screens", "mission"],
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
            var loose = false
            for w in words {
                if let m = Fuzzy.score(e.title, w, prose: e.prose) {
                    total += m.score
                    at += m.at
                    loose = loose || m.loose
                } else if let m = Fuzzy.score(e.keywords.joined(separator: " "), w, prose: e.prose) {
                    total += m.score * 0.5
                    loose = loose || m.loose
                } else {
                    ok = false
                    break
                }
            }
            // An answer never leads: it sorts under everything else that fits, and the arrows reach it.
            if e.answers { total = -1 }
            if ok { hits.append(LauncherRow(entry: e, matched: at, score: total, loose: loose)) }
        }
        // "Search notes for …" holds whatever was typed, so it doesn't count as a fit.
        if hits.contains(where: { !$0.loose && $0.entry.id != "lore.search" }) { hits.removeAll(where: \.loose) }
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
/// word starts beat prefixes beat substrings; scattered letters show only when nothing else fits. "trm" finds
/// Terminals, "ns" finds New AI Session. `prose` takes only substrings and word starts.
enum Fuzzy {
    static func score(_ text: String, _ query: String, prose: Bool = false)
        -> (score: Double, at: [Int], loose: Bool)?
    {
        let t = Array(text.lowercased())
        let q = Array(query.lowercased())
        guard !q.isEmpty else { return (0, [], false) }
        func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
        let starts = t.indices.filter { k in isWordChar(t[k]) && (k == 0 || !isWordChar(t[k - 1])) }
        if !prose && q.count > 1 && q.count <= starts.count {
            for o in 0...(starts.count - q.count) where q.indices.allSatisfy({ t[starts[o + $0]] == q[$0] }) {
                return (75 - Double(o) * 2, (0..<q.count).map { starts[o + $0] }, false)
            }
            var pick: [Int] = []
            var si = 0
            for ch in q {
                while si < starts.count && t[starts[si]] != ch { si += 1 }
                if si == starts.count { break }
                pick.append(starts[si])
                si += 1
            }
            if pick.count == q.count { return (65 - ((pick[0] > 0) ? 4 : 0), pick, false) }
        }
        if let sub = find(q, in: t) {
            let base: Double = sub == 0 ? 70 : (isWordChar(t[sub - 1]) ? 25 : 60)
            return (base - Double(sub) * 0.2, Array(sub..<(sub + q.count)), false)
        }
        if prose { return nil }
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
        return (s, at, true)
    }

    private static func find(_ q: [Character], in t: [Character]) -> Int? {
        guard q.count <= t.count else { return nil }
        return (0...(t.count - q.count)).first { t[$0..<($0 + q.count)].elementsEqual(q) }
    }
}
