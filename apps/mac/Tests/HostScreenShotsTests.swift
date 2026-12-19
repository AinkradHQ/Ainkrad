import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Hosts' shelf, quick view and page at the widths the audit checked (576, 860, 1400), night and day, in a real window
/// off the screen. With `AINKRAD_SHOTS` set to a folder each is written there as a PNG, and never otherwise.
@MainActor
struct HostScreenShotsTests: TerminalFixtures {
    private func model() -> HostsModel {
        let stores = CoreStores()
        stores.runners.load([
            Runner(
                id: "m1", name: "Ahmeds-MacBook-Pro-dev", platform: "macos-arm64", online: true, agents: [],
                version: "1", lastSeenAt: now)
        ])
        stores.projects.load(
            ["Harbor app", "Northwind Atlas", "Paper Lantern", "Workan Space", "Quiet Orchard"].enumerated().map {
                Project(
                    id: "p\($0.offset)", name: $0.element, repoUrl: nil, defaultBranch: nil, runnerId: nil,
                    createdAt: now, updatedAt: now)
            })
        var pw = HostItem(
            id: "h1",
            fields: HostFields(
                name: "audit-pw-pipe", group: "Harbor", user: "pwuser", hostname: "127.0.0.1", port: 2298,
                auth: .password, projects: ["p0"], os: "linux"))
        pw.hasPassword = true
        let hosts = [
            pw,
            HostItem(
                id: "h2",
                fields: HostFields(
                    name: "web-1", group: "Harbor", user: "deploy", hostname: "web-1.example.dev", os: "macos")),
            HostItem(id: "h3", fields: HostFields(name: "pi-garage", group: "Lab", hostname: "192.168.50.21")),
        ]
        return HostsModel(stores: stores, source: FakeHostsSource(hosts: hosts), defaults: Scratch().defaults)
    }

    private func draw(_ model: HostsModel, _ name: String, width: CGFloat, night: Bool) async throws {
        let root = HostsScreen()
            .environment(model)
            .environment(ShellModel(defaults: Scratch().defaults))
            .coreTheme()
            .frame(width: width, height: 720)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 720), styleMask: [.borderless],
            backing: .buffered, defer: false)
        // Closed by the test, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        window.backgroundColor = night ? .black : .lightGray
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        let end = Date.now.addingTimeInterval(0.8)
        while Date.now < end { try? await Task.sleep(for: .milliseconds(20)) }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"] {
            let url = URL(fileURLWithPath: folder).appending(
                path: "\(name)-\(Int(width))-\(night ? "night" : "day").png")
            try rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    @Test func shelfQuickViewAndPageDrawAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [576, 860, 1400] {
                let model = model()
                try await draw(model, "hosts-shelf", width: width, night: night)
                model.selection = "h1"
                model.quickID = "h1"
                try await draw(model, "hosts-quick", width: width, night: night)
                model.quickID = nil
                model.pageID = "h1"
                try await draw(model, "hosts-page", width: width, night: night)
            }
        }
    }
}
