import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Add Host's steps and Edit Host, drawn in a real window off the screen, night and day. Each state is drawn and
/// checked to stay inside its sheet; with `AINKRAD_SHOTS` set to a folder, each is also written there as a PNG
/// (`TEST_RUNNER_AINKRAD_SHOTS=… ak test mac`), and never otherwise.
@MainActor
struct AddHostSheetTests: TerminalFixtures {
    private func model() -> HostsModel {
        let stores = CoreStores()
        stores.runners.load([
            Runner(
                id: "m1", name: "studio-mac", platform: "macos-arm64", online: true, agents: [], version: "1",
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
            SshKeyItem(id: "k1", name: "harbor-deploy", type: "ed25519", publicKey: "p", fingerprint: "f", usedBy: 1)
        ]
        return HostsModel(
            stores: stores, source: FakeHostsSource(hosts: hosts, keys: keys),
            terminals: TerminalsModel(stores: stores, defaults: Scratch().defaults) { nil },
            defaults: Scratch().defaults)
    }

    /// Draws the open sheet and returns what it drew (and writes it when asked).
    @discardableResult
    private func draw(_ model: HostsModel, _ name: String, night: Bool) throws -> NSBitmapImageRep {
        let sheet = Group { if model.draft?.editing == nil { AddHostSheet() } else { HostSheet() } }
            .environment(model)
            .coreTheme()
            .padding(Space.s6)
            .frame(width: 640, height: 900, alignment: .top)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 640, height: 900), styleMask: [.borderless],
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
        RunLoop.main.run(until: .now.addingTimeInterval(0.6))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"] {
            let url = URL(fileURLWithPath: folder).appending(path: "\(name)-\(night ? "night" : "day").png")
            try rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        return rep
    }

    /// Every state of the guided sheet, in order, and Edit Host.
    @Test func everyStepDraws() throws {
        for night in [true, false] {
            let model = model()
            model.add(group: "Harbor")
            try draw(model, "add-1-where-empty", night: night)
            model.editDraft { $0.type("deploy@web 3.example.dev", hosts: model.hosts) }
            try draw(model, "add-1-cant-read", night: night)
            model.editDraft { $0.type("deploy@web-3.example.dev:2222", hosts: model.hosts) }
            try draw(model, "add-1-where-typed", night: night)
            model.editDraft { $0.forward() }
            try draw(model, "add-2-sign-in", night: night)
            model.editDraft { $0.fields.auth = .key(id: "k1") }
            try draw(model, "add-2-key-in-ainkrad", night: night)
            model.editDraft {
                $0.forward()
                $0.fields.projects = ["p1"]
            }
            try draw(model, "add-3-belongs", night: night)
            model.editDraft {
                $0.step = .more
                $0.fields.jumpHostID = "h2"
                $0.fields.forwards = [HostForward(localPort: 5433, remoteHost: "localhost", remotePort: 5432)]
                $0.fields.options = [HostOption(name: "ServerAliveInterval", value: "30")]
            }
            try draw(model, "add-3-more-options", night: night)
            model.editDraft { $0.forward() }
            #expect(model.draft?.step == .review)
            try draw(model, "add-4-review", night: night)
            model.edit("h1")
            try draw(model, "edit-host", night: night)
        }
    }

    /// The steps go forward only once the address reads, and back the way they came.
    @Test func theStepsFollowTheAddress() {
        var draft = HostDraft()
        draft.forward()
        #expect(draft.step == .address)
        draft.type("deploy@web-3", hosts: [])
        draft.forward()
        draft.forward()
        #expect(draft.step == .belongs)
        draft.step = .more
        draft.forward()
        #expect(draft.step == .review && draft.step.track == 3)
        draft.backward()
        #expect(draft.step == .belongs)
        draft.backward()
        draft.backward()
        #expect(draft.step == .address)
    }
}
