import AinkradKit
import AinkradUI
import AppKit
import Foundation
import Observation

/// Signals the Running command menu sends to the foreground process group.
enum TerminalSignal: String, CaseIterable, Sendable {
    case stop = "INT"
    case pause = "TSTP"
    case resume = "CONT"
    case forceQuit = "KILL"

    var title: String {
        switch self {
        case .stop: "Stop"
        case .pause: "Pause"
        case .resume: "Resume"
        case .forceQuit: "Force Quit"
        }
    }

    var symbol: String {
        switch self {
        case .stop: "stop"
        case .pause: "pause"
        case .resume: "play"
        case .forceQuit: "power"
        }
    }

    var payload: Operations.SignalTerminal.Input.Body.JsonPayload.SignalPayload {
        switch self {
        case .stop: .int
        case .pause: .tstp
        case .resume: .cont
        case .forceQuit: .kill
        }
    }
}

/// Where a terminal's screen is: the Terminals app, or an AI Session's side panel. Each place has its own link, so the
/// same terminal can show in both (one NSView can't be in two windows).
enum TerminalPlace: Sendable { case app, panel }

/// A toast in Focus: quiet, top right.
struct FocusToast: Equatable {
    let id: String
    let title: String
    let line: String
}

/// Terminals: Core's terminals and machines, which one is open (and split), Focus, the rail, the sheet and the End
/// confirm, and each screen's link. Every action of the app, its keys and the debug walk goes through here.
@MainActor @Observable
final class TerminalsModel {
    let stores: CoreStores
    @ObservationIgnored let core: () -> CoreConnection?
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var showToast: (ToastItem) -> Void = { _ in }
    /// Posts a bell notification (Settings decide whether); set by the app.
    @ObservationIgnored var notifyBell: (TerminalItem, String) -> Void = { _, _ in }
    /// Whether the Terminals app is in front and Ainkrad is active; set by the app.
    @ObservationIgnored var inFront: () -> Bool = { false }
    /// Opens a machine in Machines; set by the app.
    @ObservationIgnored var showMachine: (String) -> Void = { _ in }
    /// Brings the Terminals app forward; set by the app.
    @ObservationIgnored var showApp: () -> Void = {}
    /// Whether an AI Session's panel showing this terminal is in front (Ainkrad active, its Terminal tab open); set by
    /// the app.
    @ObservationIgnored var panelInFront: (String) -> Bool = { _ in false }

    /// The open terminal; nil shows the list.
    var openID: String?
    /// The second pane of a split (⌘D).
    var splitID: String?
    /// In a split, the pane the header and keys act on.
    var paneID: String?
    /// The list's highlighted row.
    var selection: String?
    var query = ""
    /// Focus: only the terminal, edge to edge.
    var focus = false
    /// The "Focus · ⇧⌘F or Esc to leave" hint shows.
    var focusHint = false
    var focusToast: FocusToast?
    var railHidden: Bool { didSet { defaults.set(railHidden, forKey: Prefs.railHidden.key) } }
    var draft: NewTerminalDraft?
    /// End… asks about this one.
    var confirming: String?
    var renaming: String?
    /// When each terminal last rang, until it's looked at.
    var bells: [String: Date] = [:]
    /// When each terminal last rang at all: the screen you're looking at flashes too.
    var flashes: [String: Date] = [:]
    /// Busy: a terminal is being made (⌘T twice doesn't make two).
    var creating = false
    /// The window is 640 wide or so: no split.
    var narrow = false { didSet { if narrow, splitID != nil { toggleSplit() } } }
    /// Pause: ⌃Z sent from here, and then the shell's job-control line came. Only then does the menu offer Resume
    /// (which types `fg`), so it never types into vim or a REPL.
    enum Pause: Equatable { case sent, paused }
    var pauses: [String: Pause] = [:]
    /// Terminals popped out of an AI Session's panel: the panel doesn't take them back.
    var poppedOut: Set<String> = []

    @ObservationIgnored private var links: [TerminalPlace: [String: TerminalLink]] = [:]
    @ObservationIgnored private var hintTimer: Task<Void, Never>?
    @ObservationIgnored var toastTimer: Task<Void, Never>?
    /// AI Sessions whose Terminal tab already asked for a terminal.
    @ObservationIgnored var askedPanel: Set<String> = []

    init(stores: CoreStores, defaults: UserDefaults = .standard, core: @escaping () -> CoreConnection?) {
        self.stores = stores
        self.defaults = defaults
        self.core = core
        railHidden = Prefs.railHidden.read(defaults)
        stores.terminalLines.onLine = { [weak self] id, text in self?.heardLine(id, text) }
    }

    // MARK: What shows

    var machines: [TerminalMachine] { stores.runners.records.map(TerminalMachine.init) }

    var items: [TerminalItem] { stores.terminals.records.compactMap(item) }

    func item(_ id: String?) -> TerminalItem? { id.flatMap { stores.terminals[$0] }.flatMap(item) }

    func machine(_ id: String) -> TerminalMachine? { stores.runners[id].map(TerminalMachine.init) }

    var loaded: Bool { stores.terminals.loaded }

    /// The list's groups, found by `query`.
    /// What the list, the rail, ⌘1…⌘9, Find and the counts show: no ended terminal (Ahmed, 2026-12-16), except one on
    /// screen now (open, or a split pane), which stays with its Ended card until you leave it. Core still removes
    /// ended rows an hour later.
    var listed: [TerminalItem] { items.filter { !$0.state.isEnded || $0.id == openID || $0.id == splitID } }

    var groups: [TerminalList.Group] { TerminalList.groups(listed, machines: machines, query: query) }

    /// Every terminal in list order, unfiltered: the rail, ⌘1…⌘9 and ⌃Tab.
    var order: [TerminalItem] { TerminalList.order(TerminalList.groups(listed, machines: machines)) }

    /// The terminal the header and the keys act on: the focused pane of a split, else the open one.
    var current: TerminalItem? { item(splitID != nil ? paneID ?? openID : openID) }

    /// The machine ⌘T opens on: the last one used, while it's online; else the first online one.
    var quickMachine: TerminalMachine? {
        let online = machines.filter(\.online)
        return online.first { $0.id == Prefs.terminalMachine.read(defaults) } ?? online.first
    }

    func look(_ t: TerminalItem) -> TerminalLook { TerminalLook.of(t, bell: bells[t.id], paused: isPaused(t.id)) }

    func isPaused(_ id: String) -> Bool { pauses[id] == .paused && item(id)?.state.isRunning == true }

    /// A terminal's new last line: after ⌃Z, the job-control line pauses it; any other line after that resumes it.
    func heardLine(_ id: String, _ text: String) {
        switch pauses[id] {
        case .sent where TerminalLook.isJobStopped(text): pauses[id] = .paused
        case .paused where !TerminalLook.isJobStopped(text): pauses[id] = nil
        default: break
        }
    }

    /// A Core terminal as the lists show it; a folder kind this build doesn't know is skipped.
    private func item(_ t: Terminal) -> TerminalItem? {
        let folder: TerminalFolder
        switch t.folder.kind {
        case .home: folder = .home
        case .project:
            let project = t.folder.id.flatMap { stores.projects[$0] }
            folder = .project(id: t.folder.id ?? "", name: project?.name ?? "Project", repo: t.folder.repo)
        case .session:
            let session = t.folder.id.flatMap { stores.sessions[$0] }
            folder = .session(id: t.folder.id ?? "", title: session?.title ?? "AI Session", repo: t.folder.repo)
        }
        let state: TerminalState =
            switch t.state {
            case .running: .running
            case .machineOffline: .machineOffline
            case .ended: .ended(TerminalExit(reason: t.reason?.rawValue ?? "ended", code: t.exitCode, signal: t.signal))
            }
        let branch: String? =
            if case .session(let id, _, _) = folder { stores.sessions[id]?.branch } else { nil }
        // The title its shell set (live, for a terminal no one renamed) shows over the stored label.
        return TerminalItem(
            id: t.id, machineID: t.runnerId, title: stores.terminalLines.title(t.id) ?? t.title, folder: folder,
            branch: branch, state: state, lastLine: stores.terminalLines[t.id] ?? t.lastLine ?? "", error: t.error,
            closesAt: t.closesAt, path: t.path, startedAt: t.createdAt, changedAt: t.updatedAt)
    }

    // MARK: Links

    /// The screen's link for a terminal in a place, started on first use. A finished terminal's screen keeps its output.
    func link(_ id: String, in place: TerminalPlace = .app) -> TerminalLink? {
        if let link = links[place]?[id] { return link }
        guard let core = core(), place == .app || !poppedOut.contains(id) else { return nil }
        let link = TerminalLink(id: id, open: core.terminalOpener(id), knownOffset: offset(id))
        link.onBell = { [weak self] in self?.rang(id, in: place) }
        link.onOffset = { [weak self] in self?.keep(offset: $0, for: id) }
        link.surface.onEnd = { [weak self] in self?.askEnd(id) }
        links[place, default: [:]][id] = link
        link.start()
        return link
    }

    /// A screen's link if it exists already; never starts one (a header reading its state).
    func link(cached id: String, in place: TerminalPlace = .app) -> TerminalLink? { links[place]?[id] }

    /// Every screen's link, by place (the debug `termstat:` probe).
    var allLinks: [(place: TerminalPlace, link: TerminalLink)] {
        links.flatMap { place, byID in byID.values.map { (place, $0) } }
    }

    /// Closes a screen's link here; the terminal keeps running.
    func drop(_ id: String, from place: TerminalPlace = .app) {
        links[place]?[id]?.detach()
        links[place]?[id] = nil
    }

    // MARK: Offsets

    /// Where the last screen of each terminal stood in its output, by id, in one dictionary: kept across app restarts,
    /// so the next screen can say "Resumed. Nothing was lost." Ids Core no longer lists are pruned at each write.
    private static let offsetsKey = "mac.terminals.offsets"

    private var offsets: [String: UInt64] {
        get { (defaults.dictionary(forKey: Self.offsetsKey) as? [String: NSNumber])?.mapValues(\.uint64Value) ?? [:] }
        set { defaults.set(newValue.mapValues { NSNumber(value: $0) }, forKey: Self.offsetsKey) }
    }

    func offset(_ id: String) -> UInt64? { offsets[id] }

    func keep(offset: UInt64, for id: String) {
        var kept = offsets
        kept[id] = offset
        // Only terminals Core lists keep theirs (once the list has loaded).
        if loaded {
            let listed = Set(stores.terminals.records.map(\.id))
            kept = kept.filter { listed.contains($0.key) || $0.key == id }
        }
        offsets = kept
    }

    /// Before Ainkrad quits: every screen keeps where it stood.
    func keepOffsets() {
        for (_, link) in allLinks where link.nextOffset > 0 { keep(offset: link.nextOffset, for: link.id) }
    }

    /// Core's events: a deleted terminal's screens go, and its kept offset.
    func heard(_ event: Event) {
        if event.kind == "terminal.exited" { pauses[event.subject] = nil }
        guard event.kind == "terminal.deleted" else { return }
        for place in [TerminalPlace.app, .panel] { drop(event.subject, from: place) }
        offsets[event.subject] = nil
        if openID == event.subject || splitID == event.subject { closeView(event.subject) }
    }

    // MARK: Opening

    /// Opens a terminal big, from the list (or a notification). Settings may start it in Focus, or hide the rail.
    func open(_ id: String, fromList: Bool = true) {
        if fromList {
            if Prefs.hideRailOnOpen.read(defaults) { railHidden = true }
            if Prefs.startInFocus.read(defaults), !focus { setFocus(true) }
        }
        bells[id] = nil
        if splitID == id { splitID = nil }
        openID = id
        paneID = id
        selection = id
        renaming = nil
    }

    /// ⌘1…⌘9 and the rail: shows that terminal; in a split, in the pane that has focus.
    func show(_ id: String) {
        bells[id] = nil
        guard openID != nil, let split = splitID else {
            open(id, fromList: openID == nil)
            return
        }
        if id != openID, id != split {
            if paneID == split { splitID = id } else { openID = id }
        }
        paneID = id
    }

    func jump(_ n: Int) {
        let all = order
        if all.indices.contains(n - 1) { show(all[n - 1].id) }
    }

    /// ⌃Tab, ⌃⇧Tab: the next or previous terminal.
    func cycle(_ delta: Int) {
        let all = order
        guard !all.isEmpty else { return }
        let at = all.firstIndex { $0.id == current?.id } ?? -delta
        show(all[(at + delta + all.count) % all.count].id)
    }

    /// ↑ ↓ in the list.
    func move(_ delta: Int) {
        let all = TerminalList.order(groups)
        guard !all.isEmpty else { return }
        let at = all.firstIndex { $0.id == selection } ?? (delta > 0 ? -1 : all.count)
        selection = all[min(max(at + delta, 0), all.count - 1)].id
    }

    /// ⌘[: back to the list.
    func back() {
        openID = nil
        splitID = nil
        renaming = nil
        if focus { setFocus(false) }
    }

    /// ⌘D: a second pane beside the open one (the next running terminal), or closes the split. None at 640.
    func toggleSplit() {
        if splitID != nil {
            splitID = nil
            paneID = openID
            return
        }
        guard !narrow else { return }
        guard let open = openID,
            let other = order.first(where: { $0.id != open && $0.state.isRunning })
        else {
            showToast(ToastItem("Open another terminal to split with", kind: .info))
            return
        }
        splitID = other.id
        paneID = open
    }

    /// A pane's ×: the other one stays; the terminal keeps running.
    func closePane(_ id: String) {
        if id == openID { openID = splitID }
        splitID = nil
        paneID = openID
    }

    /// The terminal left the view (ended and closed, detached, deleted).
    func closeView(_ id: String) {
        if splitID != nil, id == openID || id == splitID {
            closePane(id)
        } else if id == openID {
            back()
        }
    }

    // MARK: Hide the rail, Focus

    func toggleRail() {
        if focus {
            setFocus(false)
            railHidden = false
            return
        }
        railHidden.toggle()
    }

    func toggleFocus() { setFocus(!focus) }

    func setFocus(_ on: Bool) {
        focus = on
        focusToast = nil
        hintTimer?.cancel()
        focusHint = on
        guard on else { return }
        hintTimer = Task { [weak self] in
            try? await Task.sleep(for: TerminalMetrics.hintTime)
            guard !Task.isCancelled else { return }
            self?.focusHint = false
        }
    }
}

extension LiveStore where Record == Terminal {
    /// Undo of a Close: the record comes back as it was, though it was removed here.
    func upsertAfterUndo(_ record: Terminal) {
        var copy = record
        copy.updatedAt = .now
        upsert(copy)
    }
}
