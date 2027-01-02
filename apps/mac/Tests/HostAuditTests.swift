import AinkradKit
import AinkradUI
import Foundation
import Testing

@testable import AinkradMac

/// The Hosts audit's fixes (Docs/Audits/2026-12-19-hosts-e2e-audit.md) that are plain logic. H-1's key handling is
/// `EventModifiers.held`, tested in AinkradUI.
@MainActor
struct HostAuditTests: TerminalFixtures {
    private func model(projects: [String] = ["p1"]) -> (HostsModel, FakeHostsSource, Scratch) {
        let scratch = Scratch()
        let stores = CoreStores()
        stores.projects.load(
            projects.map {
                Project(
                    id: $0, name: $0, repoUrl: nil, defaultBranch: nil, createdAt: now, updatedAt: now)
            })
        let source = FakeHostsSource()
        return (HostsModel(stores: stores, source: source, defaults: scratch.defaults), source, scratch)
    }

    @Test func cancelWhileConnectingOpensNothing() async {
        let (model, source, _) = model()
        model.stores.runners.load([
            Runner(
                id: "m1", name: "lab-box", platform: "linux-x86_64", online: true, agents: [], version: "1",
                lastSeenAt: now)
        ])
        source.hosts = [HostItem(id: "h1", fields: HostFields(name: "web", hostname: "web.example.dev"))]
        var opened: String?
        var toasts = 0
        model.openTerminal = { opened = $0 }
        model.showToast = { _ in toasts += 1 }
        model.connect("h1")
        model.cancelConnect("h1")
        #expect(model.connecting.isEmpty)
        await model.attempts["h1"]?.value
        #expect(source.asked == ["keys h1"] && opened == nil && toasts == 0)
        // Nor does a failure that arrives after Cancel.
        source.failNext = .notFound(message: "No such host")
        model.connect("h1")
        model.cancelConnect("h1")
        await model.attempts["h1"]?.value
        #expect(opened == nil && toasts == 0)
    }

    @Test func aCancelThatComesAfterTheConnectWasSentEndsItsTerminal() async throws {
        let (model, source, _) = model()
        model.stores.runners.load([
            Runner(
                id: "m1", name: "lab-box", platform: "linux-x86_64", online: true, agents: [], version: "1",
                lastSeenAt: now)
        ])
        source.hosts = [HostItem(id: "h1", fields: HostFields(name: "web", hostname: "web.example.dev"))]
        var opened: String?
        model.openTerminal = { opened = $0 }
        // The size is read just before the request goes: Cancel lands while Core is opening the terminal.
        model.openingSize = { [unowned model] in
            model.cancelConnect("h1")
            return (80, 24)
        }
        model.connect("h1")
        try await until { source.asked.contains("end term-h1") }
        #expect(source.asked == ["keys h1", "connect h1 m1", "end term-h1"])
        #expect(opened == nil && model.connecting.isEmpty)
    }

    /// H-2: a pasted `host:abc` splits all the same, so fixing Port alone clears the problem.
    @Test func aPastedBadPortSplitsAndFixingPortClearsIt() {
        var draft = HostDraft()
        draft.host("deploy@web-1.example.dev:abc", hosts: [])
        #expect(draft.fields.hostname == "web-1.example.dev" && draft.fields.user == "deploy")
        #expect(draft.hostText == "web-1.example.dev" && draft.addressProblem == .port)
        draft.port("2222")
        #expect(draft.addressProblem == nil && draft.fields.port == 2222 && draft.canSave)
        // Out of range, the port is kept as pasted, with the range said under Port (review N10).
        draft.host("web-1.example.dev:99999", hosts: [])
        #expect(draft.fields.port == 99999 && draft.addressProblem == .port && draft.hostText == "web-1.example.dev")
        #expect(HostAddress.port(typed: "２２ab22") == 22, "ASCII digits only")
        // A paste problem that isn't the port goes when either field changes.
        draft.host("deploy@web 3.example.dev", hosts: [])
        #expect(draft.addressProblem == .shape)
        draft.port("22")
        #expect(draft.pasteProblem == nil)
    }

    /// H-3: typed a key at a time, `:digits` at the end is the port, with no red line on the way; `user@` doesn't
    /// flash either, and the port goes back when the `:` does.
    @Test func typingAPortIntoHostMovesItToPort() {
        var draft = HostDraft()
        for text in (1..."web-1:2222".count).map({ String("web-1:2222".prefix($0)) }) {
            draft.host(text, hosts: [])
            #expect(draft.addressProblem == nil, "no host error at \(text)")
        }
        #expect(draft.fields.hostname == "web-1" && draft.fields.port == 2222 && draft.hostText == "web-1:2222")
        #expect(draft.ready.name == "web-1")
        for text in ["web-1:222", "web-1:22", "web-1:2", "web-1:", "web-1"] { draft.host(text, hosts: []) }
        #expect(draft.fields.port == HostAddress.defaultPort, "the port goes with its colon")
        draft = HostDraft()
        for text in ["d", "de", "deploy", "deploy@"] { draft.host(text, hosts: []) }
        #expect(draft.fields.user == "deploy" && draft.hostText.isEmpty && draft.addressProblem == .noHost)
        // An IPv6 address keeps its colons.
        draft = HostDraft()
        draft.host("fe80::1", hosts: [])
        draft.host("fe80::12", hosts: [])
        #expect(draft.fields.hostname == "fe80::12" && draft.addressProblem == nil)
        // Typing in Port after a typed `:port` leaves Host with the host alone.
        draft = HostDraft()
        for text in ["w", "w:", "w:2"] { draft.host(text, hosts: []) }
        draft.port("2200")
        #expect(draft.hostText == "w" && draft.fields.port == 2200)
    }

    /// H-10: a space can be typed (and is said wrong); trimming happens on paste and on save only.
    @Test func hostIsTrimmedOnPasteAndSaveNotPerKey() {
        var draft = HostDraft()
        for text in ["b", "ba", "bad", "bad ", "bad h"] { draft.host(text, hosts: []) }
        #expect(draft.hostText == "bad h" && draft.addressProblem == .host)
        draft = HostDraft()
        for text in ["w", "we", "web", "web "] { draft.host(text, hosts: []) }
        #expect(draft.hostText == "web " && draft.addressProblem == nil && draft.ready.hostname == "web")
        draft = HostDraft()
        draft.host("  deploy@web-2  ", hosts: [])
        #expect(draft.hostText == "web-2" && draft.fields.user == "deploy")
    }

    /// H-4: a filter on a project that's gone falls back to All, saved too; one whose projects haven't loaded waits.
    @Test func aGoneProjectsFilterFallsBackToAll() {
        let (model, _, scratch) = model()
        model.filter = .project("prj_gone")
        #expect(model.filterGone)
        model.repairFilter()
        #expect(model.filter == .all && HostFilter(raw: Prefs.hostsFilter.read(scratch.defaults)) == .all)
        model.filter = .project("p1")
        model.repairFilter()
        #expect(model.filter == .project("p1"))
        let waiting = HostsModel(stores: CoreStores(), source: FakeHostsSource(), defaults: scratch.defaults)
        waiting.filter = .project("prj_gone")
        #expect(!waiting.filterGone, "not before projects load")
    }

    /// H-5: Generate…'s name falls back to the machine's, never a bare "-ed25519".
    @Test func generateNamesTheKeyEvenWithNothingTyped() {
        var draft = HostDraft()
        #expect(HostSheet.keyName(draft, machine: "lab-box") == "lab-box-ed25519")
        #expect(HostSheet.keyName(draft, machine: nil) == "ainkrad-ed25519")
        draft.host("web-1", hosts: [])
        #expect(HostSheet.keyName(draft, machine: "lab-box") == "web-1-ed25519")
    }

    /// H-5 (Core's key name rule): every proposed name passes it, and a refused one is said under the name field.
    @Test func proposedKeyNamesPassCoresRule() async {
        #expect(HostWords.keyName("Ahmed's key (work)") == "Ahmeds-key-work")
        #expect(HostWords.keyName("--deploy@harbor") == "deploy@harbor")
        #expect(HostWords.keyName("ключ") == nil && HostWords.keyName("") == nil)
        #expect(HostWords.keyName(String(repeating: "a", count: 80))?.count == 64)
        var draft = HostDraft()
        draft.name("prod web ✓")
        #expect(HostSheet.keyName(draft, machine: nil) == "prod-web-ed25519")
        draft = HostDraft()
        #expect(HostSheet.keyName(draft, machine: "Ahmed’s Mac") == "Ahmeds-Mac-ed25519")
        let made = KeyImportTests.key(comment: "ключ")
        #expect((try? KeyFile.read(made.text, fileName: "id work").get())?.name == "id-work")
        #expect((try? KeyFile.read(made.text).get())?.name == "imported-ed25519")
        let (model, source, _) = model()
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        source.failNext = .invalid(message: "Invalid", fields: ["name": ["Another key has that name."]])
        #expect(await model.generateKey(named: "laptop") == nil)
        #expect(model.keyNameProblem == "Another key has that name." && toasts.isEmpty)
        model.keyNameProblem = nil
        source.failNext = .invalid(message: "Invalid", fields: ["name": ["Another key has that name."]])
        _ = await model.generateKey(named: "laptop", nameShown: false)
        #expect(model.keyNameProblem == nil && toasts.count == 1)
    }

    /// H-6: Duplicate says when the saved password stays behind.
    @Test func duplicatingAPasswordHostSaysThePasswordStayed() async {
        let (model, source, _) = model()
        var toasts: [String] = []
        model.showToast = { toasts.append($0.message) }
        var item = HostItem(id: "h1", fields: HostFields(name: "web-1", hostname: "web-1", auth: .password))
        item.hasPassword = true
        source.hosts = [item, HostItem(id: "h2", fields: HostFields(name: "web-2", hostname: "web-2"))]
        model.duplicate("h1")
        model.duplicate("h2")
        for _ in 0..<20 where source.hosts.count < 4 { await Task.yield() }
        #expect(toasts == ["Duplicated web-1 — its password wasn’t copied: add it in Edit."])
    }

    /// H-16: System's chips save Core's `os` values, and a value Core holds shows as its chip.
    @Test func systemChoicesMapToOsValues() {
        #expect(HostWords.osChoice("ubuntu") == "linux" && HostWords.osChoice("macos") == "macos")
        #expect(HostWords.osChoice("Raspberry Pi OS") == "raspberry-pi" && HostWords.osChoice("windows") == "windows")
        #expect(HostWords.osChoice("") == "" && HostWords.osChoice("freebsd") == "", "unknown is Other, not Linux")
        #expect(HostWords.osChoices.allSatisfy { HostWords.osChoice($0.value) == $0.value })
        #expect(HostItem(id: "h", fields: HostFields(os: "macos")).os == "macos")
        #expect(HostItem(id: "h", fields: HostFields()).os == nil)
    }

    /// Review S16: keys reload when a host's key or jump host changes, not on every connect's `host.updated`.
    @Test func keysReloadOnlyWhenAHostsKeyOrJumpChanges() throws {
        func event(_ kind: String, _ host: CoreHost) throws -> Event {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let envelope: [String: Any] = [
                "seq": 1, "at": ISO8601DateFormatter().string(from: now), "kind": kind, "subject": host.id,
                "data": try JSONSerialization.jsonObject(with: try encoder.encode(host)),
            ]
            return try Event(json: try JSONSerialization.data(withJSONObject: envelope))
        }
        func host(key: String?, jump: String? = nil, connected: Date? = nil) -> CoreHost {
            CoreHost(
                id: "h1", name: "web-1", hostname: "web-1", port: 22,
                auth: key.map { .init(kind: .key, keyId: $0) } ?? .init(kind: .agent), jumpHostId: jump, forwards: [],
                options: .init(), projects: [], lastConnectedAt: connected, status: .reachable, createdAt: now,
                updatedAt: now)
        }
        let source = CoreHostsSource(stores: CoreStores()) { nil }
        #expect(source.keysChange(try event("host.created", host(key: "k1"))))
        #expect(!source.keysChange(try event("host.updated", host(key: "k1", connected: now))), "a connect")
        #expect(source.keysChange(try event("host.updated", host(key: "k2"))))
        #expect(source.keysChange(try event("host.updated", host(key: "k2", jump: "h2"))))
        #expect(source.keysChange(try event("host.deleted", host(key: "k2", jump: "h2"))))
        #expect(!source.keysChange(try event("host.created", host(key: nil))), "uses no key")
    }
}

extension FakeHostsSource {
    func endTerminal(_ id: String) async throws(CoreError) { calls.record("end \(id)") }
}
