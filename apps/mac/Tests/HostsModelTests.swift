import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// Hosts' model: the filter and the shelves, connecting (which machine, what opens), checking, deleting with Undo,
/// the store fed by Core's events, the keys that reach Hosts, and Hosts' own terminals.
@MainActor
struct HostsModelTests: TerminalFixtures {
    private func runner(_ id: String, _ name: String, online: Bool) -> Runner {
        Runner(id: id, name: name, platform: "linux-x86_64", online: online, agents: [], version: "1", lastSeenAt: now)
    }

    private func hostItem(_ id: String, _ name: String, group: String, projects: [String] = []) -> HostItem {
        HostItem(
            id: id,
            fields: HostFields(name: name, group: group, user: "deploy", hostname: "\(name).dev", projects: projects))
    }

    /// A model on two machines (one offline) and two projects, over a made-up source.
    private func model(hosts: [HostItem]? = nil) -> (HostsModel, FakeHostsSource, Scratch) {
        let scratch = Scratch()
        let stores = CoreStores()
        stores.runners.load([runner("m1", "lab-box", online: true), runner("m2", "studio", online: false)])
        stores.projects.load([
            Project(
                id: "p1", name: "Harbor", repoUrl: nil, defaultBranch: nil, createdAt: now,
                updatedAt: now),
            Project(
                id: "p2", name: "Atlas", repoUrl: nil, defaultBranch: nil, createdAt: now, updatedAt: now
            ),
        ])
        let source = FakeHostsSource(
            hosts: hosts ?? [
                hostItem("h1", "web-2", group: "Harbor", projects: ["p1"]),
                hostItem("h2", "web-1", group: "Harbor", projects: ["p1", "p2"]),
                hostItem("h3", "pi", group: "Lab"),
            ])
        return (
            HostsModel(stores: stores, source: source, defaults: scratch.defaults), source,
            scratch
        )
    }

    // MARK: Filters and shelves

    @Test func shelvesGroupByNameAndFollowTheFilter() {
        let (model, _, _) = model()
        #expect(model.shelves.map(\.group) == ["Harbor", "Lab"])
        #expect(model.shelves[0].hosts.map(\.name) == ["web-1", "web-2"])
        model.pick(.project("p2"))
        #expect(model.order.map(\.id) == ["h2"])
        model.pick(.none)
        #expect(model.order.map(\.id) == ["h3"])
        model.query = "harbor"
        #expect(model.shelves.isEmpty)
        #expect(model.filters.map(\.title) == ["All", "Atlas", "Harbor", "Not in a project"])
        #expect(HostShelf.count(model.hosts, .project("p1")) == 2)
    }

    @Test func theLastFilterIsKept() {
        let (model, _, scratch) = model()
        model.pick(.project("p1"))
        #expect(scratch.defaults.string(forKey: Prefs.hostsFilter.key) == "project:p1")
        let again = HostsModel(
            stores: model.stores, source: model.source, defaults: scratch.defaults)
        #expect(again.filter == .project("p1"))
        #expect(HostFilter(raw: "none") == .none && HostFilter(raw: "junk") == .all)
    }

    @Test func arrowsMoveAndTheQuickViewFollows() {
        let (model, _, _) = model()
        model.move(1)
        #expect(model.selection == "h2")
        model.glance("h2")
        model.move(1)
        #expect(model.selection == "h1" && model.quickID == "h1")
        model.move(5)
        #expect(model.selection == "h3")
        model.openPage()
        #expect(model.pageID == "h3" && model.quickID == nil)
        model.back()
        #expect(model.pageID == nil && model.selection == "h3")
    }

    @Test func addHostFromAProjectFilterStartsInIt() {
        let (model, _, _) = model()
        model.pick(.project("p2"))
        model.add(group: "Lab")
        #expect(model.draft?.fields.projects == ["p2"] && model.draft?.fields.group == "Lab")
    }

    // MARK: Connecting

    @Test func connectRunsOnTheOnlineMachineAndOpensItsTerminalInHosts() async throws {
        let (model, source, scratch) = model()
        var opened: String?
        model.openTerminal = { opened = $0 }
        model.connect("h2")
        try await until { opened != nil }
        #expect(source.asked == ["keys h2", "connect h2 m1"])
        #expect(opened == "term-h2")
        #expect(scratch.defaults.string(forKey: Prefs.hostsMachine.key) == "m1")
        #expect(model.connecting.isEmpty)
    }

    @Test func aHostTheMachineDoesntKnowAsksFirstAndTrustConnects() async throws {
        let (model, source, _) = model()
        source.keysAnswer = HostKeys(known: false, keys: [.init(type: "ED25519", fingerprint: "SHA256:abc")])
        var opened: String?
        model.openTerminal = { opened = $0 }
        model.connect("h2")
        try await until { model.fingerprints != nil }
        #expect(source.asked == ["keys h2"] && opened == nil)
        model.trustAndConnect()
        try await until { opened != nil }
        #expect(source.asked == ["keys h2", "trust h2 SHA256:abc", "keys h2", "connect h2 m1"])
    }

    @Test func connectWithNoMachineOnlineSaysSoAndAsksNothing() {
        let (model, source, _) = model()
        model.stores.runners.load([runner("m2", "studio", online: false)])
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.connect("h1")
        #expect(source.asked.isEmpty)
        #expect(toast?.message == "No machine is online to connect from")
    }

    @Test func aRefusedConnectSaysWhy() async throws {
        let (model, source, _) = model()
        source.failNext = .runnerOffline(message: "lab-box is offline")
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.connect("h1")
        try await until { toast != nil }
        #expect(toast?.kind == .error && toast?.message.hasPrefix("Unable to connect to web-2.") == true)
    }

    @Test func addAndConnectConnectsTheNewHost() async throws {
        let (model, source, _) = model()
        var opened: String?
        model.openTerminal = { opened = $0 }
        model.add()
        var draft = try #require(model.draft)
        draft.host("ops@new-box:2201", hosts: model.hosts)
        model.draft = draft
        model.save(connecting: true)
        try await until { opened != nil }
        #expect(source.asked.first == "create new-box")
        #expect(source.hosts.last?.fields.port == 2201)
        #expect(source.asked.last?.hasPrefix("connect new") == true)
    }

    // MARK: Checking, deleting

    @Test func checkingAsksOncePerMinute() async throws {
        let (model, source, _) = model()
        model.checkOnShow()
        try await until { source.asked.count == 3 }
        model.checkOnShow()
        model.check("h1", now: .now.addingTimeInterval(30))
        // Nothing more is asked within the minute; after it, once.
        model.check("h1", now: .now.addingTimeInterval(Prefs.hostsCheckEvery + 1))
        try await until { source.asked.count == 4 }
        #expect(source.asked.filter { $0 == "check h1" }.count == 2)
    }

    @Test func deleteHidesAtOnceAndUndoBringsItBack() {
        let (model, source, _) = model()
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.selection = "h1"
        model.delete()
        #expect(!model.hosts.contains { $0.id == "h1" } && model.selection == nil)
        if case .undo(let undo) = toast?.action { undo() }
        #expect(model.hosts.contains { $0.id == "h1" } && model.selection == "h1")
        #expect(source.asked.isEmpty)
    }

    @Test func aKeyInUseIsNotDeleted() {
        let (model, source, _) = model()
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.deleteKey(
            SshKeyItem(
                id: "k", name: "deploy", type: "ed25519", publicKey: "", fingerprint: "", usedBy: 2))
        #expect(source.asked.isEmpty && toast?.message.contains("used by 2 hosts") == true)
    }

    // MARK: From Core

    @Test func coreHostsMapAndKeysCountWhoUsesThem() {
        let stores = CoreStores()
        func host(_ id: String, auth: Components.Schemas.HostAuth, jump: String? = nil) -> CoreHost {
            CoreHost(
                id: id, name: id, group: "Lab", user: "ops", hostname: "\(id).dev", port: 2222, auth: auth,
                jumpHostId: jump,
                forwards: [.init(localPort: 5433, remoteHost: "localhost", remotePort: 5432)],
                options: .init(serverAliveInterval: "30"), projects: ["p1"], status: .offline, createdAt: now,
                updatedAt: now)
        }
        stores.hosts.load([
            host("a", auth: .init(kind: .key, keyId: "k1")), host("b", auth: .init(kind: .agent), jump: "a"),
            host("c", auth: .init(kind: .password)),
        ])
        stores.sshKeys.load([
            SshKey(
                id: "k1", name: "deploy", _type: "ssh-ed25519", publicKey: "p", fingerprint: "f", createdAt: now,
                usedBy: ["a", "b"])
        ])
        let source = CoreHostsSource(stores: stores) { nil }
        let a = source.hosts.first
        #expect(a?.fields.auth == .key(id: "k1") && a?.reach == .offline && a?.fields.port == 2222)
        #expect(a?.fields.options == [HostOption(name: "ServerAliveInterval", value: "30")])
        #expect(source.keys.first?.usedBy == 2 && source.keys.first?.type == "ed25519")
    }

    @Test func anEditSendsEmptyToClearAndANewHostLeavesItOut() {
        let fields = HostFields(name: "web", hostname: "web.dev")
        let edit = Components.Schemas.EditHost(fields)
        let add = Components.Schemas.NewHost(fields)
        #expect(edit.group == "" && edit.jumpHostId == "" && edit.notes == "")
        #expect(add.group == nil && add.jumpHostId == nil && add.auth?.kind == .agent)
    }

    // MARK: Keys and terminals

    @Test func commandNInHostsAddsAHost() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.go(.hosts)
        shell.run(.newSession)
        #expect(shell.addHostRequest == 1 && shell.newSessionRequest == 0)
        shell.go(.terminals)
        shell.run(.newSession)
        #expect(shell.newSessionRequest == 1)
        #expect(ShellShortcut.addHost.defaultCombo == KeyCombo("h", [.command, .control]))
        #expect(ShellShortcut.goHosts.route == .hosts && Route.hosts.command == .goHosts)
        #expect(HostKey.openPage.keys == "⌘↓" && HostKey.find.keys == "⌥⌘F" && HostKey.connect.keys == "↩")
    }

    @Test func theLauncherListsHostsAndReturnConnects() {
        let shell = ShellModel(defaults: Scratch().defaults)
        shell.hosts = [ShellItem(id: "h1", title: "db-primary", detail: "ubuntu@10.0.4.12")]
        var connected: String?
        shell.connectHost = { connected = $0 }
        let row = Launcher.rank(Launcher.entries(shell), query: "db").first
        #expect(row?.entry.target == .action(.connectHost(id: "h1")))
        let before = shell.route
        shell.perform(.connectHost(id: "h1"))
        // Connect opens the terminal in Terminals itself: Hosts isn't brought in front first.
        #expect(connected == "h1" && shell.route == before)
    }

    /// Recent sessions are loaded again for the host an event is about: the host, or the host of its terminal.
    @Test func eventsNameTheHostWhoseSessionsChanged() throws {
        func event(_ kind: String, subject: String, data: some Encodable) throws -> Event {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let json = try JSONSerialization.jsonObject(with: try encoder.encode(data))
            let envelope: [String: Any] = [
                "seq": 1, "at": ISO8601DateFormatter().string(from: now), "kind": kind, "subject": subject,
                "data": json,
            ]
            return try Event(json: try JSONSerialization.data(withJSONObject: envelope))
        }
        var ssh = terminal("t1", age: 10)
        ssh.hostId = "h1"
        let shown = [
            "h2": [HostSession(id: "t9", machineName: "lab-box", startedAt: now, duration: nil, running: true)]
        ]
        #expect(CoreHostsSource.host(of: try event("terminal.created", subject: "t1", data: ssh), shown: shown) == "h1")
        #expect(
            CoreHostsSource.host(of: try event("terminal.deleted", subject: "t9", data: ["id": "t9"]), shown: shown)
                == "h2")
        #expect(
            CoreHostsSource.host(of: try event("host.updated", subject: "h3", data: ["id": "h3"]), shown: shown) == "h3"
        )
        #expect(
            CoreHostsSource.host(
                of: try event("terminal.created", subject: "t2", data: terminal("t2", age: 1)), shown: shown) == nil)
        #expect(
            CoreHostsSource.host(of: try event("session.updated", subject: "s", data: ["id": "s"]), shown: shown) == nil
        )
    }

    // MARK: Audit fixes (2026-12-17)

    /// H-3: Add Host from anywhere opens the sheet once, also in a Hosts window that opens because of it.
    @Test func addHostFromAnywhereOpensTheSheetOnce() {
        let (model, _, _) = model()
        model.answerAddHost(0)
        #expect(model.draft == nil)
        model.answerAddHost(1)
        #expect(model.draft != nil)
        model.draft = nil
        model.answerAddHost(1)
        #expect(model.draft == nil)
    }

    /// H-9: a jump host still in use is refused in words at once, never hidden for the Undo window.
    @Test func aJumpHostInUseIsNotDeleted() {
        var inner = hostItem("h4", "inner", group: "Lab")
        inner.fields.jumpHostID = "h3"
        let (model, source, _) = model(hosts: [hostItem("h3", "bastion", group: "Lab"), inner])
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.delete("h3")
        #expect(model.hosts.count == 2 && source.asked.isEmpty)
        #expect(toast?.message == "Unable to delete bastion: inner jumps through it. Change that first.")
    }

    /// H-13: a new host or a machine coming online has the shelf check again.
    @Test func theShelfChecksAgainWhenHostsOrTheMachineChange() {
        let (model, source, _) = model()
        let before = model.checkKey
        source.hosts.append(hostItem("h9", "new", group: "Lab"))
        #expect(model.checkKey != before)
    }

    /// H-16: Install through a jump host that signs in with a stored key is refused in words.
    @Test func installThroughAStoredKeyJumpIsRefused() {
        var bastion = hostItem("h3", "bastion", group: "Lab")
        bastion.fields.auth = .key(id: "k1")
        var inner = hostItem("h4", "inner", group: "Lab")
        inner.fields.jumpHostID = "h3"
        let (model, _, _) = model(hosts: [bastion, inner])
        var ran = false
        model.runInTerminal = { _, _, _ in ran = true }
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        let key = SshKeyItem(id: "k2", name: "laptop", type: "ed25519", publicKey: "p", fingerprint: "f", usedBy: 0)
        model.install(key, on: "h4")
        #expect(!ran && toast?.kind == .warn)
        model.install(key, on: "h3")
        #expect(ran)
    }

    /// H-18: a missing ~/.ssh/config and an unreadable one say different things.
    @Test func aMissingConfigAndAnUnreadableOneSayDifferentThings() throws {
        let (model, _, scratch) = model()
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.startImport(reading: scratch.folder.appending(path: "config"))
        #expect(toast?.message == "There is no ~/.ssh/config on this Mac to import from")
        try FileManager.default.createDirectory(at: scratch.folder, withIntermediateDirectories: true)
        model.startImport(reading: scratch.folder)
        #expect(toast?.kind == .error && toast?.message.hasPrefix("Unable to read ~/.ssh/config.") == true)
    }

    /// H-20 and H-30: a failed load says so, and an imported key gets its toast.
    @Test func failedSessionsAndImportedKeysSaySo() async {
        let source = CoreHostsSource(stores: CoreStores()) { nil }
        await source.loadSessions(of: "h1")
        #expect(source.sessionsFailed(of: "h1"))
        let (model, _, _) = model()
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        _ = await model.importKey(named: "laptop", privateKey: "-----BEGIN OPENSSH PRIVATE KEY-----")
        #expect(toast?.message == "Imported laptop")
    }

    /// H-4: a host Core keeps with no group sits on the "Hosts" shelf, not a blank one.
    @Test func aHostWithNoGroupSitsOnTheHostsShelf() {
        let host = CoreHost(
            id: "a", name: "a", hostname: "a.dev", port: 22, auth: .init(kind: .agent), forwards: [], options: .init(),
            projects: [], status: .behindJump, createdAt: now, updatedAt: now)
        let item = HostItem(host)
        #expect(item.group == HostDraft.defaultGroup && item.reach == .behindJump)
        #expect(HostWords.reach(.behindJump).word == "Via jump host")
    }

    // MARK: Senior review (2026-12-17)

    /// The chain is walked as Core walks it (nearest first, three hops at most, a loop stops), and Install is refused
    /// when any hop signs in with a stored key.
    @Test func theJumpChainIsWalkedAndEveryHopIsChecked() {
        var bastion = hostItem("h1", "bastion", group: "Lab")
        bastion.fields.auth = .key(id: "k1")
        var mid = hostItem("h2", "mid", group: "Lab")
        mid.fields.jumpHostID = "h1"
        var inner = hostItem("h3", "inner", group: "Lab")
        inner.fields.jumpHostID = "h2"
        let (model, _, _) = model(hosts: [bastion, mid, inner])
        #expect(model.jumpChain(of: inner).map(\.id) == ["h2", "h1"])
        #expect(model.command(inner).hasPrefix("ssh -J deploy@bastion.dev,deploy@mid.dev "))
        var ran = false
        model.runInTerminal = { _, _, _ in ran = true }
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        let key = SshKeyItem(id: "k2", name: "laptop", type: "ed25519", publicKey: "p", fingerprint: "f", usedBy: 0)
        model.install(key, on: "h3")
        #expect(!ran && toast?.message.hasPrefix("Unable to install through bastion:") == true)
        // A loop stops instead of spinning.
        var a = hostItem("a", "a", group: "Lab")
        a.fields.jumpHostID = "b"
        var b = hostItem("b", "b", group: "Lab")
        b.fields.jumpHostID = "a"
        let (loop, _, _) = self.model(hosts: [a, b])
        #expect(loop.jumpChain(of: a).map(\.id) == ["b"])
    }

    /// Two quick changes to one host both stay: the second is made on top of the first.
    @Test func quickProjectTogglesDontOverwriteEachOther() async throws {
        let (model, source, _) = model()
        model.toggle("h3", project: "p1")
        model.toggle("h3", project: "p2")
        try await until { source.asked.filter { $0 == "update h3" }.count == 2 }
        #expect(Set(model.host("h3")?.fields.projects ?? []) == ["p1", "p2"])
    }

    /// A click on a tile toggles its quick view, another tile switches it, and closing keeps the selection.
    @Test func aClickTogglesTheQuickViewAndTheSelectionFollows() {
        let (model, _, _) = model()
        model.glance("h1")
        #expect(model.quickID == "h1" && model.selection == "h1")
        model.glance("h2")
        #expect(model.quickID == "h2" && model.selection == "h2")
        model.glance("h2")
        #expect(model.quickID == nil && model.selection == "h2")
        model.glance("h3")
        model.closeQuickView()
        #expect(model.quickID == nil && model.selection == "h3")
    }

    /// Every Connect ends in Terminals: the app's wiring opens the terminal there and brings Terminals forward, as a
    /// terminal opened in Terminals itself.
    @Test func aConnectOpensTheTerminalInTerminals() async throws {
        let scratch = Scratch()
        let stores = CoreStores()
        stores.runners.load([runner("m1", "lab-box", online: true)])
        stores.terminals.load([terminal("t1", age: 10)])
        let shell = ShellModel(defaults: scratch.defaults)
        let terminals = TerminalsModel(stores: stores, defaults: scratch.defaults) { nil }
        let hosts = HostsModel.wired(shell: shell, stores: stores, windows: .over(shell, terminals)) { nil }
        shell.go(.hosts)
        hosts.openTerminal("t1")
        #expect(shell.route == .terminals && terminals.openID == "t1" && terminals.selection == "t1")
        // ⌘K and the rest go through the model's connect, which hands its terminal to this.
        let (model, _, _) = model()
        var opened: String?
        model.openTerminal = { opened = $0 }
        model.connect("h1")
        try await until { opened == "term-h1" }
    }

    // MARK: The saved password

    /// The request carries a password only when one was typed, "" on Clear, and nothing otherwise.
    @Test func theRequestCarriesThePasswordOnlyWhenItChanges() {
        let fields = HostFields(name: "web", hostname: "web.dev", auth: .password)
        #expect(Components.Schemas.NewHost(fields, password: .set("s3cret")).password == "s3cret")
        #expect(Components.Schemas.NewHost(fields).password == nil)
        #expect(Components.Schemas.EditHost(fields, password: .keep).password == nil)
        #expect(Components.Schemas.EditHost(fields, password: .clear).password == "")
        #expect(Components.Schemas.EditHost(fields, password: .set("new")).password == "new")
    }

    /// Typed: set. Empty: keep. Clear on a saved one: clear. A jump host: never sent (a saved one goes). Another way to
    /// sign in: nothing sent (Core drops it).
    @Test func theDraftSaysWhatHappensToThePassword() {
        var add = HostDraft(fields: HostFields(hostname: "web", auth: .password))
        #expect(add.passwordChange == .keep && !add.savesPassword)
        add.password = "s3cret"
        #expect(add.passwordChange == .set("s3cret") && add.savesPassword)
        add.fields.auth = .agent
        #expect(add.passwordChange == .keep)
        var edit = HostDraft(fields: HostFields(hostname: "web", auth: .password), editing: "h1", passwordSaved: true)
        #expect(edit.passwordChange == .keep && edit.savesPassword)
        edit.clearingPassword = true
        #expect(edit.passwordChange == .clear && !edit.savesPassword)
        edit.clearingPassword = false
        edit.fields.jumpHostID = "h2"
        #expect(edit.passwordBlocked && edit.passwordChange == .clear)
        add = HostDraft(fields: HostFields(hostname: "web", auth: .password))
        add.password = "a\tb"
        #expect(add.passwordProblem != nil && !add.canSave)
    }

    /// Saving sends the change once, and the sheet's password goes with the sheet.
    @Test func savingSendsThePasswordOnce() async throws {
        let (model, source, _) = model()
        model.add()
        var draft = try #require(model.draft)
        draft.host("ops@new-box", hosts: model.hosts)
        draft.fields.auth = .password
        draft.password = "s3cret"
        model.draft = draft
        model.save()
        try await until { !source.passwords.isEmpty }
        #expect(source.passwords == [.set("s3cret")] && model.draft == nil)
        #expect(!source.asked.joined().contains("s3cret"))
        #expect(HostWords.keyChip(.password, keys: [], savedPassword: true) == "Password · saved")
        #expect(HostWords.keyChip(.password, keys: []) == "Password")
    }
}
