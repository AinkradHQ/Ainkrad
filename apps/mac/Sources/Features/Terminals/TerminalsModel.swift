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
    private(set) var bells: [String: Date] = [:]
    /// Paused from here (Pause → Resume).
    private(set) var paused: Set<String> = []
    /// Busy: a terminal is being made (⌘T twice doesn't make two).
    private(set) var creating = false

    @ObservationIgnored private var links: [TerminalPlace: [String: TerminalLink]] = [:]
    @ObservationIgnored private var hintTimer: Task<Void, Never>?
    @ObservationIgnored private var toastTimer: Task<Void, Never>?
    /// AI Sessions whose Terminal tab already asked for a terminal.
    @ObservationIgnored var askedPanel: Set<String> = []

    init(stores: CoreStores, defaults: UserDefaults = .standard, core: @escaping () -> CoreConnection?) {
        self.stores = stores
        self.defaults = defaults
        self.core = core
        railHidden = Prefs.railHidden.read(defaults)
    }

    // MARK: What shows

    var machines: [TerminalMachine] { stores.runners.records.map(TerminalMachine.init) }

    var items: [TerminalItem] { stores.terminals.records.compactMap(item) }

    func item(_ id: String?) -> TerminalItem? { id.flatMap { stores.terminals[$0] }.flatMap(item) }

    func machine(_ id: String) -> TerminalMachine? { stores.runners[id].map(TerminalMachine.init) }

    var loaded: Bool { stores.terminals.loaded }

    /// The list's groups, found by `query`.
    var groups: [TerminalList.Group] { TerminalList.groups(items, machines: machines, query: query) }

    /// Every terminal in list order, unfiltered: the rail, ⌘1…⌘9 and ⌃Tab.
    var order: [TerminalItem] { TerminalList.order(TerminalList.groups(items, machines: machines)) }

    /// The terminal the header and the keys act on: the focused pane of a split, else the open one.
    var current: TerminalItem? { item(splitID != nil ? paneID ?? openID : openID) }

    /// The machine ⌘T opens on: the last one used, while it's online; else the first online one.
    var quickMachine: TerminalMachine? {
        let online = machines.filter(\.online)
        return online.first { $0.id == Prefs.terminalMachine.read(defaults) } ?? online.first
    }

    func look(_ t: TerminalItem) -> TerminalLook {
        TerminalLook.of(t, bell: bells[t.id], paused: paused.contains(t.id))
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
        return TerminalItem(
            id: t.id, machineID: t.runnerId, title: t.title, folder: folder, branch: branch, state: state,
            lastLine: stores.terminalLines[t.id] ?? t.lastLine ?? "", error: t.error, startedAt: t.createdAt,
            changedAt: t.updatedAt)
    }

    // MARK: Links

    /// The screen's link for a terminal in a place, started on first use. A finished terminal's screen keeps its output.
    func link(_ id: String, in place: TerminalPlace = .app) -> TerminalLink? {
        if let link = links[place]?[id] { return link }
        guard let core = core() else { return nil }
        let link = TerminalLink(id: id, open: core.terminalOpener(id))
        link.onBell = { [weak self] in self?.rang(id) }
        links[place, default: [:]][id] = link
        link.start()
        return link
    }

    /// Every screen's link, by place (the debug `termstat:` probe).
    var allLinks: [(place: TerminalPlace, link: TerminalLink)] {
        links.flatMap { place, byID in byID.values.map { (place, $0) } }
    }

    /// Closes a screen's link here; the terminal keeps running.
    func drop(_ id: String, from place: TerminalPlace = .app) {
        links[place]?[id]?.detach()
        links[place]?[id] = nil
    }

    /// Core's events: a deleted terminal's screens go.
    func heard(_ event: Event) {
        guard event.kind == "terminal.deleted" else { return }
        for place in [TerminalPlace.app, .panel] { drop(event.subject, from: place) }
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

    /// ⌘D: a second pane beside the open one (the next running terminal), or closes the split.
    func toggleSplit() {
        if splitID != nil {
            splitID = nil
            paneID = openID
            return
        }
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
    private func closeView(_ id: String) {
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
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            self?.focusHint = false
        }
    }

    // MARK: Making terminals

    /// ⌘T: a terminal in the home folder of the last machine, at once.
    func quickOpen(on machineID: String? = nil) {
        guard let machine = machineID.flatMap(self.machine) ?? quickMachine, machine.online else {
            showToast(ToastItem("No machine is online to open a terminal on", kind: .info))
            return
        }
        create(on: machine.id, folder: Components.Schemas.TerminalFolder(kind: .home))
    }

    /// ⌥⌘T: the sheet, starting on the last machine.
    func showSheet() {
        draft = NewTerminalDraft(machine: quickMachine?.id ?? machines.first?.id ?? "")
    }

    func create(on machineID: String, folder: Components.Schemas.TerminalFolder, title: String? = nil) {
        guard !creating, let core = core() else { return }
        creating = true
        defaults.set(machineID, forKey: Prefs.terminalMachine.key)
        Task {
            defer { creating = false }
            do throws(CoreError) {
                let made = try await core.call {
                    try await $0.createTerminal(
                        body: .json(.init(runnerId: machineID, folder: folder, cols: 100, rows: 30, title: title))
                    ).created.body.json
                }
                stores.terminals.upsert(made)
                draft = nil
                open(made.id, fromList: true)
            } catch {
                showToast(ToastItem("Unable to open a terminal. \(error.line)", kind: .error))
            }
        }
    }

    /// "Restart in Same Folder": a new terminal where the ended one was; the old one closes.
    func restart(_ id: String) {
        guard let t = stores.terminals[id] else { return }
        create(on: t.runnerId, folder: t.folder, title: t.title)
        remove(id, undo: false)
    }

    // MARK: Acting on one

    func rename(_ id: String, to title: String) {
        renaming = nil
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let core = core(), stores.terminals[id]?.title != title else { return }
        stores.terminals.edit(id) { $0.title = title }
        Task {
            do throws(CoreError) {
                let renamed = try await core.call {
                    try await $0.updateTerminal(path: .init(id: id), body: .json(.init(title: title))).ok.body.json
                }
                stores.terminals.upsert(renamed)
            } catch {
                showToast(ToastItem("Unable to rename the terminal. \(error.line)", kind: .error))
            }
        }
    }

    func signal(_ id: String, _ signal: TerminalSignal) {
        guard let core = core() else { return }
        if signal == .pause { paused.insert(id) } else { paused.remove(id) }
        Task {
            do throws(CoreError) {
                _ = try await core.call {
                    try await $0.signalTerminal(path: .init(id: id), body: .json(.init(signal: signal.payload)))
                        .noContent
                }
            } catch {
                showToast(ToastItem("Unable to send \(signal.title). \(error.line)", kind: .error))
            }
        }
    }

    /// End…: asks first unless Settings say not to.
    func askEnd(_ id: String) {
        guard item(id)?.state.isEnded == false else { return remove(id, undo: true) }
        if Prefs.confirmEnd.read(defaults) { confirming = id } else { end(id) }
    }

    /// Ends the shell and everything in it. "Don't ask again" turns the confirm off.
    func end(_ id: String, dontAsk: Bool = false) {
        confirming = nil
        if dontAsk { defaults.set(false, forKey: Prefs.confirmEnd.key) }
        guard let core = core(), let t = item(id) else { return }
        closeView(id)
        drop(id)
        drop(id, from: .panel)
        Task {
            do throws(CoreError) {
                _ = try await core.call { try await $0.deleteTerminal(path: .init(id: id)) }
                showToast(ToastItem("Ended “\(t.title)”"))
            } catch {
                showToast(ToastItem("Unable to end the terminal. \(error.line)", kind: .error))
            }
        }
    }

    /// Close (an ended one): it leaves the list, with Undo while the toast shows; Core forgets it after that.
    func remove(_ id: String, undo: Bool) {
        guard let core = core(), let record = stores.terminals[id] else { return }
        closeView(id)
        drop(id)
        stores.terminals.remove(id)
        let delete = Task { [core] in
            if undo { try? await Task.sleep(for: .seconds(ToastItem("", action: .undo({})).lifetime)) }
            guard !Task.isCancelled else { return }
            _ = try? await core.call { try await $0.deleteTerminal(path: .init(id: id)) }
        }
        guard undo else { return }
        showToast(
            ToastItem(
                "Closed “\(record.title)”",
                action: .undo { [weak self] in
                    delete.cancel()
                    self?.stores.terminals.upsertAfterUndo(record)
                }))
    }

    /// Detach: closes it here, keeps it running on its machine.
    func detach(_ id: String? = nil) {
        guard let t = item(id ?? current?.id) else { return }
        closeView(t.id)
        drop(t.id)
        let machine = machine(t.machineID)?.name ?? "its machine"
        showToast(
            ToastItem(
                "Detached “\(t.title)”. It keeps running on \(machine).",
                action: .undo { [weak self] in self?.open(t.id, fromList: false) }))
    }

    func copyFolderPath(_ id: String) {
        guard let t = item(id) else { return }
        CoreClipboard.copy(t.folder.label)
        showToast(ToastItem("Copied \(t.folder.label)"))
    }

    // MARK: The bell

    /// A terminal rang. The one you're looking at only flashes; another is marked in the list and the rail, gets a
    /// quiet toast in Focus, and a notification when Settings ask for one.
    func rang(_ id: String) {
        guard let t = item(id) else { return }
        let looking = inFront() && (id == openID || id == splitID)
        guard !looking else { return }
        bells[id] = .now
        let machine = machine(t.machineID)?.name ?? ""
        if focus, inFront() {
            focusToast = FocusToast(id: id, title: "\(t.title) rang its bell", line: "\(machine) · \(t.lastLine)")
            toastTimer?.cancel()
            toastTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4.2))
                guard !Task.isCancelled else { return }
                self?.focusToast = nil
            }
        }
        if Prefs.terminalBell.read(defaults) { notifyBell(t, machine) }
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
