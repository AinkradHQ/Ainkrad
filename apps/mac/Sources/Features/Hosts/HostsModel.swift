import AinkradKit
import AinkradUI
import AppKit
import Foundation
import Observation

/// Hosts: the shelf (its filter, search and selection), the quick view, the open page, the sheets, and every action on
/// a host. Connecting opens a terminal through `openTerminal`, which shows it in Terminals.
@MainActor @Observable
final class HostsModel {
    let stores: CoreStores
    let source: any HostsSource
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var showToast: (ToastItem) -> Void = { _ in }
    /// Shows a terminal for a host in Terminals (a connect, a recent session); set by the app.
    @ObservationIgnored var openTerminal: (String) -> Void = { _ in }
    /// The grid a connect's terminal starts at; set by the app to what Terminals' screen will give it.
    @ObservationIgnored var openingSize: () -> (cols: Int, rows: Int) = { TerminalMetrics.openSize }
    /// Opens a shell on a machine and types a command in it (Install on Host…); set by the app.
    @ObservationIgnored var runInTerminal: (_ command: String, _ machineID: String, _ title: String) -> Void = {
        _, _, _ in
    }

    var filter: HostFilter { didSet { defaults.set(filter.raw, forKey: Prefs.hostsFilter.key) } }
    var query = ""
    /// The search field has the cursor: its own Esc comes first.
    var searching = false
    /// The tile the keys act on.
    var selection: String?
    /// The host in the slide-over quick view.
    var quickID: String?
    /// The host whose page is open.
    var pageID: String?
    var draft: HostDraft?
    var importing: ImportDraft?
    var keysShown = false
    /// Core refused the name a key was to be made or imported under: said under the name field until it changes.
    var keyNameProblem: String?
    /// Hosts being connected to (Connect shows busy).
    var connecting: Set<String> = []
    /// A first connect waits on this: the host's keys, for Trust and Connect (the fingerprint card).
    var fingerprints: FingerprintAsk?
    /// Deleted here, waiting out the Undo toast before Core is told.
    var hidden: Set<String> = []
    /// Bumped when the filter changes: the tiles rise once more.
    private(set) var rise = 0

    @ObservationIgnored private var asked: [String: Date] = [:]
    @ObservationIgnored private var answeredAddHost = 0
    @ObservationIgnored private var updates: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var noteSaves: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private(set) var attempts: [String: Task<Void, Never>] = [:]

    init(stores: CoreStores, source: any HostsSource, defaults: UserDefaults = .standard) {
        self.stores = stores
        self.source = source
        self.defaults = defaults
        filter = HostFilter(raw: Prefs.hostsFilter.read(defaults))
    }

    // MARK: What shows

    var hosts: [HostItem] { source.hosts.filter { !hidden.contains($0.id) } }
    var keys: [SshKeyItem] { source.keys }
    var loaded: Bool { source.loaded }

    func host(_ id: String?) -> HostItem? { id.flatMap { id in hosts.first { $0.id == id } } }

    var shelves: [HostShelf.Shelf] { HostShelf.shelves(hosts, filter: filter, query: query) }
    var order: [HostItem] { HostShelf.order(shelves) }
    var groups: [String] { HostShelf.groups(hosts) }

    /// The filter row: All, each project, Not in a project.
    var filters: [(filter: HostFilter, title: String)] {
        [(.all, "All")] + stores.projects.records.map { (.project($0.id), $0.name) } + [(.none, "Not in a project")]
    }

    /// The filter is on a project this Core no longer has (deleted, or another Core's): known once projects load.
    var filterGone: Bool {
        guard case .project(let id) = filter, stores.projects.loaded else { return false }
        return stores.projects[id] == nil
    }

    /// A gone project's filter falls back to All, and the saved filter with it.
    func repairFilter() {
        if filterGone { filter = .all }
    }

    func title(of filter: HostFilter) -> String { filters.first { $0.filter == filter }?.title ?? "All" }

    func projectName(_ id: String) -> String { stores.projects[id]?.name ?? "Project" }

    var machines: [TerminalMachine] { stores.runners.records.map(TerminalMachine.init) }

    /// The machine ssh runs on: the one picked last (or in Settings) while it's online, else the first online one.
    var connectMachine: TerminalMachine? {
        let online = machines.filter(\.online)
        return online.first { $0.id == Prefs.hostsMachine.read(defaults) } ?? online.first
    }

    func jumpHost(of host: HostItem) -> HostItem? { self.host(host.fields.jumpHostID) }

    /// Every jump host on the way, nearest the target first, as Core walks it: at most `maxJumps`, and a loop stops.
    func jumpChain(of host: HostItem) -> [HostItem] {
        var chain: [HostItem] = []
        var next = jumpHost(of: host)
        while let hop = next, chain.count < Self.maxJumps, hop.id != host.id,
            !chain.contains(where: { $0.id == hop.id })
        {
            chain.append(hop)
            next = jumpHost(of: hop)
        }
        return chain
    }

    /// Core connects through at most this many jump hosts.
    static let maxJumps = 3

    func command(_ host: HostItem) -> String {
        HostWords.command(host.fields, jumps: jumpChain(of: host).map(\.fields))
    }

    func pick(_ filter: HostFilter) {
        guard filter != self.filter else { return }
        self.filter = filter
        rise += 1
        if let id = selection, !order.contains(where: { $0.id == id }) { selection = order.first?.id }
    }

    // MARK: Moving

    /// ← → on the shelf; the quick view, when open, follows.
    func move(_ delta: Int) {
        let all = order
        guard !all.isEmpty else { return }
        let at = all.firstIndex { $0.id == selection } ?? (delta > 0 ? -1 : all.count)
        selection = all[min(max(at + delta, 0), all.count - 1)].id
        if quickID != nil { quickID = selection }
    }

    /// A click on a tile: its quick view, or another host in it (in place); a click on the host it shows closes it. The
    /// selection follows the host shown.
    func glance(_ id: String) {
        selection = id
        quickID = quickID == id ? nil : id
    }

    /// A click on the shelf's empty space, or Esc: the quick view closes; the selection stays.
    func closeQuickView() { quickID = nil }

    /// Open Page, ⌘↓: the host's full page.
    func openPage(_ id: String? = nil) {
        guard let id = id ?? quickID ?? selection, host(id) != nil else { return }
        quickID = nil
        selection = id
        pageID = id
        check(id)
    }

    /// ⌘[ or Esc on a page: back to the shelf, the tile still selected.
    func back() { pageID = nil }

    /// A host removed elsewhere can't stay open.
    func dropStale() {
        if host(pageID) == nil { pageID = nil }
        if host(quickID) == nil { quickID = nil }
        if host(selection) == nil { selection = nil }
    }

    // MARK: Connecting

    /// Return, a double click, Connect: a terminal running ssh on the connecting machine, shown in Terminals.
    func connect(_ id: String? = nil, from machineID: String? = nil) {
        guard let host = host(id ?? quickID ?? selection ?? pageID), !connecting.contains(host.id) else { return }
        guard let machine = machineID.flatMap({ id in machines.first { $0.id == id && $0.online } }) ?? connectMachine
        else {
            showToast(ToastItem("No machine is online to connect from", kind: .info))
            return
        }
        connecting.insert(host.id)
        attempts[host.id] = Task {
            // A cancelled attempt is already off `connecting`, which may hold the next one by now.
            defer { if !Task.isCancelled { connecting.remove(host.id) } }
            do throws(CoreError) {
                // A host the machine doesn't know yet: the card first, not ssh's yes/no prompt in the terminal
                // (2026-12-26).
                let keys = try await source.hostKeys(host.id, from: machine.id, trust: [])
                guard !Task.isCancelled else { return }
                if !keys.known {
                    fingerprints = FingerprintAsk(
                        host: host.id, name: host.name, machine: machine.id, machineName: machine.name, keys: keys.keys)
                    return
                }
                let size = openingSize()
                // Its own task: cancelling the request would lose the id of a terminal Core had already opened.
                let request = Task { () async -> Result<String, CoreError> in
                    do throws(CoreError) {
                        return .success(
                            try await source.connect(host.id, from: machine.id, cols: size.cols, rows: size.rows))
                    } catch {
                        return .failure(error)
                    }
                }
                let terminal = try await request.value.get()
                guard !Task.isCancelled else { return end(terminal, to: host.name) }
                defaults.set(machine.id, forKey: Prefs.hostsMachine.key)
                quickID = nil
                openTerminal(terminal)
            } catch {
                guard !Task.isCancelled else { return }
                showToast(ToastItem("Unable to connect to \(host.name). \(error.line)", kind: .error))
            }
        }
    }

    /// Ends the ssh session a cancelled connect opened. In its own task: the cancelled one can't ask Core anything.
    private func end(_ terminal: String, to name: String) {
        Task {
            do throws(CoreError) {
                try await source.endTerminal(terminal)
            } catch {
                let words = "Unable to end the cancelled connection to \(name): it is still open in Terminals."
                showToast(ToastItem("\(words) \(error.line)", kind: .error))
            }
        }
    }

    /// Trust and Connect on the fingerprint card: the machine adds the keys shown, then the connect goes on.
    func trustAndConnect() {
        guard let ask = fingerprints else { return }
        fingerprints = nil
        connecting.insert(ask.host)
        attempts[ask.host] = Task {
            do throws(CoreError) {
                _ = try await source.hostKeys(ask.host, from: ask.machine, trust: ask.keys.map(\.fingerprint))
            } catch {
                guard !Task.isCancelled else { return }
                connecting.remove(ask.host)
                showToast(ToastItem("Unable to trust \(ask.name). \(error.line)", kind: .error))
                return
            }
            guard !Task.isCancelled else { return }
            connecting.remove(ask.host)
            connect(ask.host, from: ask.machine)
        }
    }

    /// Cancel beside "Connecting…": nothing opens (a terminal Core had already opened is ended), and no failure is
    /// said.
    func cancelConnect(_ id: String) {
        attempts[id]?.cancel()
        connecting.remove(id)
    }

    /// The machine a page's Connect runs from ("from studio-mac ⌄").
    func useMachine(_ id: String) { defaults.set(id, forKey: Prefs.hostsMachine.key) }

    // MARK: Reachability

    /// What, when it changes, has the shelf check again: the hosts (a new one) and the machine that checks (one that
    /// came online, or the stores' first load). Each host is still asked at most once a minute.
    var checkKey: [String] { hosts.map(\.id) + [connectMachine?.id ?? ""] }

    /// The shelf showed (or `checkKey` changed): each host not checked in the last minute is asked about once, never
    /// again in a loop.
    func checkOnShow() {
        guard Prefs.hostsCheckOnShow.read(defaults) else { return }
        for host in hosts { check(host.id) }
    }

    /// Asks a machine about one host, unless it was checked (or asked) less than a minute ago.
    func check(_ id: String, now: Date = .now) {
        guard let host = host(id), connectMachine != nil else { return }
        let recent = [host.checkedAt, asked[id]].compactMap { $0 }.max()
        if let recent, now.timeIntervalSince(recent) < Prefs.hostsCheckEvery { return }
        asked[id] = now
        Task { _ = try? await source.check(id, from: connectMachine?.id) }
    }

    // MARK: Changing hosts

    /// The shell's Add Host… (⌃⌘H, the launcher), answered once each, also by a Hosts window that opens because of it.
    func answerAddHost(_ request: Int) {
        guard request != answeredAddHost else { return }
        answeredAddHost = request
        if request > 0 { add() }
    }

    /// Add Host…: in the group asked for, and in the project the shelf is filtered by.
    func add(group: String? = nil) {
        var fields = HostFields()
        fields.group = group ?? selectionGroup ?? groups.first ?? HostDraft.defaultGroup
        if case .project(let id) = filter { fields.projects = [id] }
        draft = HostDraft(fields: fields)
    }

    private var selectionGroup: String? { host(selection)?.group }

    /// Changes the open sheet's draft through a copy: writing `draft?.x = …` in place crashed twice (exclusivity).
    func editDraft(_ change: (inout HostDraft) -> Void) {
        guard var copy = draft else { return }
        change(&copy)
        draft = copy
    }

    /// Edit…, ⌘E; Add Forward… opens it at Advanced.
    func edit(_ id: String? = nil, advanced: Bool = false) {
        guard let host = host(id ?? pageID ?? quickID ?? selection) else { return }
        var draft = HostDraft(fields: host.fields, editing: host.id, passwordSaved: host.hasPassword)
        if advanced { draft.advanced = true }
        self.draft = draft
    }

    /// Add Host's Return (or ⌘Return, which connects too) and Edit Host's Save.
    func save(connecting: Bool = false) {
        guard let draft, draft.canSave else { return }
        let fields = draft.ready
        let password = draft.passwordChange
        self.draft = nil
        Task {
            do throws(CoreError) {
                if let id = draft.editing {
                    _ = try await source.update(id, fields, password: password)
                } else {
                    let host = try await source.create(fields, password: password)
                    selection = host.id
                    if connecting { connect(host.id) }
                }
            } catch {
                self.draft = draft
                showToast(ToastItem("Unable to save \(fields.name). \(error.line)", kind: .error))
            }
        }
    }

    /// Changes a host. A host's changes go one after another, each on top of the one before (two quick project
    /// toggles both stay, never the second over the first).
    func update(_ id: String, _ change: @escaping @MainActor (inout HostFields) -> Void) {
        let previous = updates[id]
        updates[id] = Task {
            await previous?.value
            guard let host = host(id) else { return }
            var fields = host.fields
            change(&fields)
            do throws(CoreError) {
                _ = try await source.update(id, fields, password: .keep)
            } catch {
                showToast(ToastItem("Unable to change \(host.name). \(error.line)", kind: .error))
            }
        }
    }

    func duplicate(_ id: String) {
        guard let host = host(id) else { return }
        var fields = host.fields
        fields.name = "\(fields.name) copy"
        Task {
            do throws(CoreError) {
                selection = try await source.create(fields, password: .keep).id
                // A saved password never leaves Core, so the copy has none: said, not left to be found at connect.
                if host.fields.auth == .password, host.hasPassword {
                    showToast(ToastItem("Duplicated \(host.name) — its password wasn’t copied: add it in Edit."))
                }
            } catch {
                showToast(ToastItem("Unable to duplicate \(host.name). \(error.line)", kind: .error))
            }
        }
    }

    func move(_ id: String, toGroup group: String) { update(id) { $0.group = group } }

    func toggle(_ id: String, project: String) {
        update(id) { fields in
            if fields.projects.contains(project) {
                fields.projects.removeAll { $0 == project }
            } else {
                fields.projects.append(project)
            }
        }
    }

    /// Notes save as you type, once the typing pauses.
    func saveNotes(_ id: String, _ text: String) {
        noteSaves[id]?.cancel()
        noteSaves[id] = Task {
            try? await Task.sleep(for: Prefs.hostsNotesSettle)
            guard !Task.isCancelled else { return }
            update(id) { $0.notes = text }
        }
    }

    /// Delete, ⌘⌫: it leaves at once, with Undo while the toast shows; Core forgets it after that.
    /// ponytail: the delete waits the toast's lifetime, as Terminals' Close does.
    func delete(_ id: String? = nil) {
        guard let host = host(id ?? pageID ?? quickID ?? selection) else { return }
        // Core refuses to delete a jump host still in use: say so at once, instead of hiding it for the Undo window.
        let jumpers = hosts.filter { $0.fields.jumpHostID == host.id }.map(\.name)
        guard jumpers.isEmpty else {
            let who = jumpers.count == 1 ? "\(jumpers[0]) jumps" : "\(jumpers.joined(separator: ", ")) jump"
            showToast(ToastItem("Unable to delete \(host.name): \(who) through it. Change that first.", kind: .warn))
            return
        }
        hidden.insert(host.id)
        dropStale()
        let delete = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ToastItem.actionLifetime))
            guard !Task.isCancelled, let self else { return }
            do throws(CoreError) {
                try await source.delete(host.id)
            } catch {
                showToast(ToastItem("Unable to delete \(host.name). \(error.line)", kind: .error))
            }
            hidden.remove(host.id)
        }
        showToast(
            ToastItem(
                "Deleted \(host.name)",
                action: .undo { [weak self] in
                    delete.cancel()
                    self?.hidden.remove(host.id)
                    self?.selection = host.id
                }))
    }

    func copyCommand(_ id: String) {
        guard let host = host(id) else { return }
        CoreClipboard.copy(command(host))
        showToast(ToastItem("Copied the SSH command for \(host.name)"))
    }
}

/// The fingerprint card's question: a host the connecting machine has never seen, and the keys it shows.
struct FingerprintAsk: Identifiable, Equatable {
    let host: String
    let name: String
    let machine: String
    /// The machine's name, for the card's words.
    let machineName: String
    let keys: [HostKeys.Key]
    var id: String { host }
}
