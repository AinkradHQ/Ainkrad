import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// The quick view's motion, in a real window off the screen: it slides in once, one way, without a jump, while the
/// shelf's columns change once; switching host doesn't slide it again; closing slides it out once. Each frame of the
/// slide is heard through `coreMotionProbe`. Nothing is written to disk.
@MainActor
struct HostQuickViewMotionTests: TerminalFixtures {
    /// What the probe heard, in order.
    @MainActor final class Heard {
        var events: [(name: String, value: Double)] = []
        func values(_ name: String) -> [Double] { events.filter { $0.name == name }.map(\.value) }
    }

    /// The shelf as Hosts shows it, with a focus binding of its own.
    private struct Shelf: View {
        @FocusState private var find: Bool
        var body: some View { HostShelfView(width: .wide, morph: nil, findFocused: $find) }
    }

    private func window(_ model: HostsModel, heard: Heard) -> NSWindow {
        let shell = ShellModel(defaults: Scratch().defaults)
        let root = Shelf()
            .environment(model)
            .environment(shell)
            .environment(\.coreMotionProbe, CoreMotionProbe { name, value in heard.events.append((name, value)) })
            .coreTheme()
            .frame(width: 1400, height: 800)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 1400, height: 800), styleMask: [.borderless],
            backing: .buffered, defer: false)
        // Closed by the test, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: root)
        window.orderFrontRegardless()
        return window
    }

    /// Lets the window draw for `seconds`: animations run on its display link.
    private func run(_ seconds: Double) async {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func steady(_ values: [Double], rising: Bool) -> Bool {
        zip(values, values.dropFirst()).allSatisfy { rising ? $1 >= $0 - 0.0001 : $1 <= $0 + 0.0001 }
    }

    /// The largest step between two frames: a jump would be most of the way at once.
    private func largestStep(_ values: [Double]) -> Double {
        zip(values, values.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }

    @Test func theQuickViewSlidesOnceAndTheShelfReflowsOnce() async throws {
        let stores = CoreStores()
        stores.runners.load([
            Runner(
                id: "m1", name: "lab-box", platform: "linux-x86_64", online: true, agents: [], version: "1",
                lastSeenAt: now)
        ])
        let hosts = (1...8).map { n in
            HostItem(
                id: "h\(n)",
                fields: HostFields(name: "web-\(n)", group: "Harbor", user: "deploy", hostname: "w\(n).dev"))
        }
        let model = HostsModel(
            stores: stores, source: FakeHostsSource(hosts: hosts),
            terminals: TerminalsModel(stores: stores, defaults: Scratch().defaults) { nil },
            defaults: Scratch().defaults)
        let heard = Heard()
        let window = window(model, heard: heard)
        defer { window.close() }
        await run(0.4)

        // Open: frames from near 0 up to 1, rising every frame, no step that skips most of the way; one reflow.
        heard.events = []
        model.glance("h1")
        await run(0.6)
        let opening = heard.values("slideOver")
        #expect(opening.count >= 4, "the slide drew \(opening.count) frames")
        #expect((opening.first ?? 1) < 0.5 && opening.last == 1)
        #expect(steady(opening, rising: true))
        #expect(largestStep(opening) < 0.5)
        #expect(heard.values("shelf.columns").count == 1)
        #expect(model.selection == "h1")

        // Another host: the panel stays where it is (no frame below fully in), and the shelf keeps its columns.
        heard.events = []
        model.glance("h2")
        await run(0.4)
        #expect(heard.values("slideOver").allSatisfy { $0 == 1 })
        #expect(heard.values("shelf.columns").isEmpty)
        #expect(model.quickID == "h2" && model.selection == "h2")

        // The same host again closes it: frames from 1 down, falling every frame, without a jump; one reflow.
        heard.events = []
        model.glance("h2")
        await run(0.6)
        let closing = heard.values("slideOver")
        #expect(closing.count >= 4, "the slide drew \(closing.count) frames")
        #expect(steady(closing, rising: false))
        #expect(largestStep(closing) < 0.5)
        #expect(heard.values("shelf.columns").count == 1)
        #expect(model.quickID == nil && model.selection == "h2")
    }
}
