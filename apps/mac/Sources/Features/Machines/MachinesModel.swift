import AinkradKit
import AinkradUI
import Foundation
import Observation
import SwiftUI

/// What Machines shows (Ahmed, 2026-12-13, the approved mockup `Designs/rebuild/machines`, "B · Network map"): the
/// map's search and selection, the machine whose page is open, Add Machine while its sheet is open, and the apps signed in to
/// Core. Machines, sessions and logins come from the shared `CoreStores`; devices are asked for here.
@MainActor @Observable
final class MachinesModel {
    let stores: CoreStores
    private let connection: @MainActor () -> CoreConnection?
    /// The paired Core now, for the model's extensions.
    var connectionNow: CoreConnection? { connection() }

    var query = ""
    /// The machine or device the map's panel shows; nil hides it.
    var selected: String?
    /// The machine whose page is open; nil shows the map.
    var open: String? {
        didSet { if open != oldValue { selected = nil } }
    }
    /// Add Machine, while its sheet is open.
    var join: JoinFlow?
    /// The machine Rename… or Remove Machine… asks about.
    var renaming: Runner?
    var removing: Runner?
    /// The app Revoke… asks about.
    var revoking: Device?
    /// Apps and machines signed in to Core: apps are listed, machines give their join date.
    private(set) var devices: [Device] = []
    /// This Mac's device id, from `/me`: it can't revoke itself.
    private(set) var me: String?
    /// Core's accounts, which every machine's sessions use: the shared store keeps them live.
    var accounts: [LoginAccount] { stores.logins.records.map(LoginAccount.init) }
    @ObservationIgnored var showToast: (ToastItem) -> Void = { _ in }
    @ObservationIgnored var openSession: (String) -> Void = { _ in }
    @ObservationIgnored var openProject: (String) -> Void = { _ in }
    @ObservationIgnored private var answeredAddMachine = 0
    /// The map played its entrance once: coming back from a page doesn't replay it.
    @ObservationIgnored var mapIntroDone = false
    /// The search field has the cursor: its own Esc clears it, Machines' closer stays out of the way.
    @ObservationIgnored var searching = false
    /// Bumped by each devices load: only the newest load's replies are kept.
    @ObservationIgnored private var loads = 0
    /// The paired Core, so the screen reloads devices when it changes (a reconnect, a new pairing).
    var connectionID: ObjectIdentifier? { connection().map(ObjectIdentifier.init) }

    init(stores: CoreStores, connection: @escaping @MainActor () -> CoreConnection?) {
        self.stores = stores
        self.connection = connection
    }

    // MARK: Lists

    /// The machines the search finds, online first.
    var shown: [Runner] { MachineFacts.sorted(stores.runners.records.filter { MachineFacts.matches($0, query) }) }

    /// Apps signed in to Core, oldest first (machines are on the map already).
    var apps: [Device] { devices.filter { $0.kind == .app } }

    func agents(of runner: Runner) -> [Components.Schemas.AgentInfo] { MachineFacts.agents(runner, accounts: accounts) }

    func slots(_ runner: Runner) -> SlotCount { MachineFacts.slots(runner, sessions: stores.sessions.records) }

    /// The projects with AI Sessions on the machine.
    func projects(on runner: Runner) -> [Project] {
        let here = Set(
            stores.sessions.records.filter { $0.runnerId == runner.id && $0.archived != true }.map(\.projectId))
        return stores.projects.records.filter { here.contains($0.id) }
    }

    /// When the machine joined: its device's creation.
    func joined(_ runner: Runner) -> Date? { devices.first { $0.id == runner.id }?.createdAt }

    /// Which of Core's accounts a ready agent uses, or why it can't start.
    func loginLine(_ agent: Components.Schemas.AgentInfo) -> String {
        guard agent.ready else { return MachineFacts.reason(agent) }
        return MachineFacts.accountLine(agent, accounts: accounts)
    }

    func needsAccount(_ agent: Components.Schemas.AgentInfo) -> Bool {
        MachineFacts.needsAccount(agent, accounts: accounts)
    }

    /// Loads the devices and this Mac's id; quietly, as the map shows without them. Loads may overlap (a
    /// burst of events): only the newest one's replies are kept, so an older reply can't win.
    func loadDevices() async {
        guard let core = connection() else { return }
        loads += 1
        let load = loads
        async let devices = try? core.call { try await $0.listDevices().ok.body.json }
        async let me = try? core.call { try await $0.getMe().ok.body.json }
        let (d, m) = await (devices, me)
        guard load == loads else { return }
        if let d { withAnimation(Self.change) { self.devices = d } }
        if let m { self.me = m.device.id }
        dropStale()
    }

    /// Core's events the stores don't keep: a device joined, was renamed or revoked;
    func heard(_ event: Event) {
        if event.kind == "device.updated", let device = try? event.data(as: Device.self) { renamed(device) }
        if event.kind.hasPrefix("device.") { Task { await loadDevices() } }
        if event.kind == "device.revoked" || event.kind == "runner.offline" { dropStale() }
        if join != nil { noticeJoin() }
    }

    /// A machine renamed anywhere (the CLI, another app): `device.updated` carries a device, not a machine, so the
    /// machine's copy takes the new name here.
    private func renamed(_ device: Device) {
        if var runner = stores.runners[device.id], runner.name != device.name {
            runner.name = device.name
            stores.runners.upsert(runner)
        }
    }

    /// A machine or app that is gone (removed elsewhere) can't stay open in the panel or the page.
    func dropStale() {
        let runners = Set(stores.runners.records.map(\.id))
        if let open, !runners.contains(open), stores.runners.loaded { self.open = nil }
        if let selected, !runners.contains(selected), !devices.contains(where: { $0.id == selected }) {
            self.selected = nil
        }
    }

    // MARK: Add Machine

    /// Answers the shell's Add Machine… (the menu, ⌃⌘M, the launcher) once per request.
    func answerAddMachine(_ request: Int) {
        guard request != answeredAddMachine else { return }
        answeredAddMachine = request
        if request > 0 { startJoin() }
    }

    func startJoin() {
        // Before Core's machines load, every machine would look new: the flow learns them on the first look instead.
        join = JoinFlow(known: stores.runners.loaded ? Set(stores.runners.records.map(\.id)) : nil)
        Task { await makeCode() }
    }

    /// Asks Core for a 10-minute code and its install line; New Code asks again. A reply for a sheet that was closed
    /// (or replaced) in the meantime is dropped.
    func makeCode() async {
        guard let flow = join?.id else { return }
        join?.reset()
        guard let core = connection() else {
            join?.failure = "Connect to your Core first."
            return
        }
        do {
            let code = try await core.call {
                try await $0.createPairCode(body: .json(.init(kind: .runner))).ok.body.json
            }
            guard join?.id == flow else { return }
            guard let install = code.install else {
                join?.failure = "Core gave no install line. Update Core and try again."
                return
            }
            join?.install = install
            join?.expiresAt = code.expiresAt
        } catch {
            guard join?.id == flow else { return }
            join?.failure = error.line
        }
    }

    func copied() { join?.copied = true }

    /// A machine said hello: if it is a new one, the sheet shows it joined.
    /// The toast says "Added <name>" the moment it joins, not when the sheet closes.
    func noticeJoin() {
        guard var flow = join else { return }
        let found = flow.notice(stores.runners.records, loaded: stores.runners.loaded)
        if flow != join { join = flow }
        if found, let id = flow.joined, let name = stores.runners[id]?.name { showToast(ToastItem("Added \(name)")) }
    }

    /// Done: the sheet closes, and the new machine is picked on the map (or its page opens).
    func finishJoin(open page: Bool) {
        guard case .joined(let id) = join?.phase() else { return }
        join = nil
        if page { open = id } else { selected = id }
    }

    // MARK: Changes

    func rename(_ runner: Runner, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != runner.name, let core = connection() else { return }
        do {
            let device = try await core.call {
                try await $0.renameDevice(path: .init(id: runner.id), body: .json(.init(name: name))).ok.body.json
            }
            renamed(device)
            devices = devices.map { $0.id == device.id ? device : $0 }
            showToast(ToastItem("Renamed \(runner.name) to \(device.name)"))
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
    }

    /// Install: the machine installs a missing agent into its own folder, in the background. Core answers with the
    /// agent `installing`; the machine's next hello (`runner.online`) says whether it is ready now, or why not.
    func install(_ agent: Components.Schemas.AgentInfo, on runner: Runner) async {
        guard let core = connection() else { return }
        do throws(CoreError) {
            let updated = try await core.call {
                try await $0.installRunnerAgent(path: .init(id: runner.id, agent: agent.id)).accepted.body.json
            }
            stores.runners.upsert(updated)
        } catch .runnerOffline {
            showToast(ToastItem("\(runner.name) is offline. Install \(agent.name) once it's back.", kind: .error))
        } catch .runnerTimeout {
            showToast(ToastItem("\(runner.name) didn't answer. Try again.", kind: .error))
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
    }

    /// Remove Machine: revokes its device, so it stops taking AI Sessions and needs a new code to join again.
    func remove(_ runner: Runner) async {
        // From its page: back to the map first, so the node is there to fade out when it leaves (the map animates any
        // machine leaving, also one that Core's event takes out first).
        if open == runner.id {
            open = nil
            try? await Task.sleep(for: .seconds(MapMotion.backToMap))
        }
        guard await revokeDevice(runner.id) else { return }
        withAnimation(Self.change) {
            stores.runners.remove(runner.id)
            if selected == runner.id { selected = nil }
        }
        showToast(ToastItem("Removed \(runner.name)"))
    }

    func revoke(_ device: Device) async {
        guard MachineFacts.canRevoke(device, me: me), await revokeDevice(device.id) else { return }
        // The node leaves and the bus re-flows to the apps that stay.
        withAnimation(Self.change) {
            devices.removeAll { $0.id == device.id }
            if selected == device.id { selected = nil }
        }
        showToast(ToastItem("Revoked \(device.name). It is signed out."))
    }

    /// How a list change moves: the UI ease, or a fade under Reduce Motion.
    private static var change: Animation {
        Motion.calm(Motion.out(Motion.ui), NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func revokeDevice(_ id: String) async -> Bool {
        guard let core = connection() else { return false }
        do {
            _ = try await core.call { try await $0.revokeDevice(path: .init(id: id)).noContent }
            return true
        } catch {
            showToast(ToastItem(error.line, kind: .error))
            return false
        }
    }
}

#if DEBUG
extension MachinesModel {
    /// For `-shellPreview`: made-up machines, sessions and devices, no Core. `-machinesOpen <id>` opens a machine's
    /// page, `-machinesSelect <id>` its panel on the map.
    func preview() {
        let now = Date.now
        defer {
            open = UserDefaults.standard.string(forKey: "machinesOpen")
            selected = UserDefaults.standard.string(forKey: "machinesSelect")
        }
        // Machines judge only the program; the accounts are Core's (Claude has one here, Codex none).
        let agent = { (id: String, name: String, ready: Bool) in
            Components.Schemas.AgentInfo(
                id: id, name: name, ready: ready, error: ready ? nil : "It stopped while starting.", needsLogin: true)
        }
        stores.runners.load([
            Runner(
                id: "m1", name: "build-box", platform: "linux-x86_64", online: true,
                agents: [
                    agent("claude", "Claude Code", true), agent("codex", "Codex", true),
                    .init(
                        id: "gemini", name: "Antigravity", ready: false, error: "Not installed on this machine.",
                        installable: true),
                    .init(
                        id: "opencode", name: "OpenCode", ready: false, error: "Not installed on this machine.",
                        installable: true, installing: true),
                ], version: "0.4.1",
                lastSeenAt: now, slots: 4, memoryMb: 1024),
            Runner(
                id: "m2", name: "studio-mac", platform: "macos-arm64", online: true,
                agents: [agent("claude", "Claude Code", true), agent("codex", "Codex", true)], version: "0.4.1",
                lastSeenAt: now.addingTimeInterval(-40), slots: 2, memoryMb: 32768),
            Runner(
                id: "m3", name: "lab-pi", platform: "linux-aarch64", online: false,
                agents: [agent("claude", "Claude Code", true)], version: "0.3.9",
                lastSeenAt: now.addingTimeInterval(-7200), slots: 1),
        ])
        let session = { (id: String, runner: String, project: String, title: String, state: SessionState) in
            Session(
                id: id, projectId: project, runnerId: runner, agent: "claude", title: title, state: state, branch: "b",
                branches: [], mode: nil, pendingAsk: nil, usage: .init(input: 0, output: 0, costUsd: nil), error: nil,
                archived: false, createdAt: now.addingTimeInterval(-600), updatedAt: now)
        }
        stores.sessions.load([
            session("s1", "m1", "p1", "Speed up route search", .working),
            session("s2", "m1", "p1", "Pick a cache for map tiles", .asking),
            session("s3", "m1", "p2", "Parse the sensor log format", .working),
            session("s4", "m1", "p3", "Speed up the deals board", .waiting),
            session("s5", "m2", "p4", "Fix coupon rounding for EU orders", .working),
            session("s7", "m3", "p5", "Add a word count to the toolbar", .interrupted),
        ])
        let project = { (id: String, name: String) in
            Project(id: id, name: name, repoUrl: nil, defaultBranch: nil, createdAt: now, updatedAt: now)
        }
        stores.projects.load([
            project("p1", "Northwind Atlas"), project("p2", "Tidepool"), project("p3", "Harbor CRM"),
            project("p4", "Lanterna"), project("p5", "Quill"),
        ])
        let device = { (id: String, name: String, kind: Components.Schemas.DeviceKind, platform: String, ago: Double) in
            Device(
                id: id, name: name, kind: kind, platform: platform, createdAt: now.addingTimeInterval(-86_400 * 9),
                lastSeenAt: now.addingTimeInterval(-ago))
        }
        devices = [
            device("d1", "MacBook Pro", .app, "macos-arm64", 0), device("m1", "build-box", .runner, "linux-x86_64", 0),
            device("d2", "iPhone", .app, "ios-arm64", 1500),
            device("d3", "CLI on a laptop", .app, "linux-x86_64", 259_200),
        ]
        me = "d1"
        stores.logins.load([
            Login(
                id: "lgn_1", agent: "claude", label: "river@example.com", priority: 1, state: .ready, limitedUntil: nil,
                kind: .subscription, version: 1, updatedAt: now, updatedBy: "dev")
        ])
    }
}
#endif
