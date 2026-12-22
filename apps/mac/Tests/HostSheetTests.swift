import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Add Host, Edit Host and Keys. Every run checks that each state is no wider than its sheet. With `AINKRAD_SHOTS` set
/// to a folder (`TEST_RUNNER_AINKRAD_SHOTS=… ak test mac`), each state is also drawn in a real window off the screen,
/// night and day, and written there as a PNG; without it the drawing tests are skipped.
@MainActor
struct HostSheetTests: TerminalFixtures {
    private func model() -> HostsModel {
        let stores = CoreStores()
        stores.runners.load([
            Runner(
                id: "m1", name: "Ahmeds-MacBook-Pro-dev", platform: "macos-arm64", online: true, agents: [],
                version: "1",
                lastSeenAt: now)
        ])
        stores.projects.load(
            [("p1", "Harbor app"), ("p2", "Northwind Atlas"), ("p3", "Paper Lantern")].map {
                Project(
                    id: $0.0, name: $0.1, repoUrl: nil, defaultBranch: nil, runnerId: nil, createdAt: now,
                    updatedAt: now)
            })
        let hosts = [("h1", "web-1", "Harbor"), ("h2", "bastion", "Lab"), ("h3", "build-mini", "Personal")].map {
            HostItem(
                id: $0.0, fields: HostFields(name: $0.1, group: $0.2, user: "deploy", hostname: "\($0.1).example.dev"))
        }
        let keys = [
            SshKeyItem(
                id: "k1", name: "harbor-deploy", type: "ed25519", publicKey: "p",
                fingerprint: "SHA256:gNSIRW+2Iyiuvsdp/bgjy38bvWHw6wQm3tuoXrl3WjQ", usedBy: 1),
            SshKeyItem(
                id: "k2", name: "northwind-atlas-production-bastion-deploy-key-2026", type: "RSA", publicKey: "p",
                fingerprint: "SHA256:jHSkPpCcPGqMYNXIjab5tedtLNdAzN4kbdiLwodDff8", usedBy: 12),
        ]
        return HostsModel(
            stores: stores, source: FakeHostsSource(hosts: hosts, keys: keys),
            defaults: Scratch().defaults)
    }

    /// Pictures are drawn only when asked for.
    nonisolated static let shooting = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"] != nil

    /// No state of Add Host, Edit Host (Advanced open) or its Import Key page is wider than the sheet: a field that ran
    /// past the sheet's edge did once.
    @Test func everyStateFitsTheSheetsWidth() {
        let model = model()
        func width(_ view: some View) -> CGFloat {
            NSHostingView(rootView: view.environment(model).coreTheme()).fittingSize.width
        }
        model.add(group: "Harbor")
        model.editDraft { $0.host("deploy@web-3.example.dev:2222", hosts: model.hosts) }
        #expect(width(HostSheet()) <= CoreModalWidth.wide + 1)
        model.edit("h1")
        model.editDraft {
            $0.advanced = true
            $0.fields.forwards = [HostForward(localPort: 5433, remoteHost: "localhost", remotePort: 5432)]
        }
        #expect(width(HostSheet()) <= CoreModalWidth.wide + 1)
        #expect(width(HostSheet(importingKey: KeyImportDraft())) <= CoreModalWidth.wide + 1)
        #expect(width(KeysSheet()) <= CoreModalWidth.wide + 1)
    }

    /// Draws the open sheet and returns what it drew (and writes it when asked).
    @discardableResult
    private func draw(
        _ model: HostsModel, _ name: String, night: Bool, sheet: some View = HostSheet()
    ) throws -> NSBitmapImageRep {
        let sheet =
            sheet
            .environment(model)
            .coreTheme()
            .padding(Space.s6)
            .frame(width: 640, height: 1000, alignment: .top)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 640, height: 1000), styleMask: [.borderless],
            backing: .buffered, defer: false)
        // Closed by the test, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        window.backgroundColor = night ? .black : .lightGray
        let host = NSHostingView(rootView: sheet)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        // One wait for the sheet's entrance to settle before it is captured.
        RunLoop.main.run(until: .now.addingTimeInterval(0.6))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"] {
            let url = URL(fileURLWithPath: folder).appending(path: "\(name)-\(night ? "night" : "day").png")
            try rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        return rep
    }

    /// Add Host empty, filled with a key and with a password, a host it can't read, and Edit Host with Advanced open.
    @Test(.enabled(if: shooting)) func everyStateDraws() throws {
        for night in [true, false] {
            let model = model()
            model.add(group: "Harbor")
            try draw(model, "add-empty", night: night)
            model.editDraft { $0.host("deploy@web 3.example.dev", hosts: model.hosts) }
            try draw(model, "add-bad-host", night: night)
            // A `:port` typed by hand: no red line, the port moves to Port.
            model.add(group: "Harbor")
            for text in (1..."web-3:2222".count).map({ String("web-3:2222".prefix($0)) }) {
                model.editDraft { $0.host(text, hosts: model.hosts) }
            }
            try draw(model, "add-typed-port", night: night)
            model.editDraft {
                $0.host("deploy@web-3.example.dev:2222", hosts: model.hosts)
                $0.fields.auth = .key(id: "k1")
            }
            try draw(model, "add-filled-key", night: night)
            model.editDraft {
                $0.fields.auth = .password
                $0.password = "correct horse"
            }
            try draw(model, "add-filled-password", night: night)
            model.edit("h1")
            model.editDraft {
                $0.advanced = true
                $0.fields.projects = ["p1"]
                $0.fields.jumpHostID = "h2"
                $0.fields.os = "ubuntu"
                $0.fields.forwards = [HostForward(localPort: 5433, remoteHost: "localhost", remotePort: 5432)]
            }
            try draw(model, "edit-advanced", night: night)
            // A host whose password is saved: the field says so (it is never fetched), with Clear beside it.
            model.draft = HostDraft(
                fields: HostFields(
                    name: "web-1", group: "Harbor", user: "deploy", hostname: "web-1.example.dev", auth: .password),
                editing: "h1", passwordSaved: true)
            try draw(model, "edit-password-saved", night: night)
        }
    }

    /// Import Key in Keys: the drop zone empty and with a file dragged over it, a file chosen (and one with a
    /// passphrase) with its preview, a public key refused, the list with a long name; and Add Host's Import Key page.
    @Test(.enabled(if: shooting)) func importKeyDraws() throws {
        let scratch = Scratch()
        try FileManager.default.createDirectory(at: scratch.folder, withIntermediateDirectories: true)
        func file(_ name: String, _ text: String) throws -> URL {
            let url = scratch.folder.appending(path: name)
            try Data(text.utf8).write(to: url)
            return url
        }
        var chosen = KeyImportDraft()
        chosen.load(try file("id_harbor", KeyImportTests.key(comment: "deploy@harbor").text))
        var locked = KeyImportDraft()
        locked.load(try file("id_work", KeyImportTests.key(comment: "", cipher: "aes256-ctr").text))
        var refused = KeyImportDraft()
        refused.load(try file("id_harbor.pub", "ssh-ed25519 AAAAC3Nza deploy@harbor\n"))
        var over = KeyImportDraft()
        over.targeted = true
        let states = [
            ("import-drop-empty", KeyImportDraft()), ("import-drag-over", over), ("import-file-chosen", chosen),
            ("import-passphrase", locked), ("import-public-key", refused),
        ]
        for night in [true, false] {
            let model = model()
            try draw(model, "keys-long-name", night: night, sheet: KeysSheet())
            for (name, draft) in states {
                try draw(model, name, night: night, sheet: KeysSheet(asking: .importing, importing: draft))
            }
            model.add(group: "Harbor")
            model.editDraft { $0.host("deploy@web-3.example.dev", hosts: model.hosts) }
            try draw(model, "add-import-key", night: night, sheet: HostSheet(importingKey: chosen))
        }
    }
}
