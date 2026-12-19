import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradEditor

/// The editor drawn in a real window off the screen, Night and Day, at the mockup's 1400 × 820: a full note (links,
/// checklist, code, quote, table, rule, image, a missing link), the same note scrolled to its end, and the `[[`
/// picker open. Every run checks the drawing isn't blank; with `AINKRAD_SHOTS` set to a folder, the PNGs are written
/// there to compare with the mockup's shots.
@MainActor
@Suite(.serialized)
struct EditorShotsTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]
    static let size = CGSize(width: 1400, height: 820)

    @Test(arguments: ["night", "day"])
    func aFullNote(theme: String) async throws {
        let (window, controller) = try await draw(Fixtures.release, theme: theme, caretAfter: "## What is new")
        defer { window.close() }
        try await shot(window, "editor-\(theme)-01-full-note")
        controller.textView?.scrollToEndOfDocument(nil)
        try await shot(window, "editor-\(theme)-02-table-image-rule")
    }

    @Test(arguments: ["night", "day"])
    func theLinkPicker(theme: String) async throws {
        let (window, controller) = try await draw(
            Fixtures.queueWorker, theme: theme, caretAfter: "Rollout follows [[har")
        defer { window.close() }
        #expect(controller.picker?.rows.first?.candidate.title == "Harbor deploy")
        try await shot(window, "editor-\(theme)-09-link-picker")
    }

    @Test func aMissingLinkShowsItsPopover() async throws {
        let (window, controller) = try await draw(Fixtures.release, theme: "night", caretAfter: "# Release")
        defer { window.close() }
        let tv = try #require(controller.textView)
        tv.scrollToEndOfDocument(nil)
        await run(0.2)
        let offset = (tv.string as NSString).range(of: "Load test results").location
        let rect = tv.glyphRects(of: NSRange(location: offset, length: 4)).first ?? .zero
        controller.showMissing("Load test results", at: rect, in: tv)
        try await shot(window, "editor-night-03-missing-link")
        #expect(controller.missing?.title == "Load test results")
    }

    @Test func aDiffDrawsWells() async throws {
        let text = Fixtures.release
        let lines = text.components(separatedBy: "\n")
        let removed = try #require(lines.firstIndex(of: "- The queue worker moves to its own host"))
        var settings = LoreEditorSettings(topInset: 40, bottomInset: 80, editable: false)
        settings.lineWells = [removed: .removed, removed + 1: .added]
        let (window, _) = try await draw(text, theme: "night", caretAfter: nil, settings: settings)
        defer { window.close() }
        try await shot(window, "editor-night-40-diff")
    }

    // MARK: Drawing

    private func draw(
        _ text: String, theme: String, caretAfter: String?,
        settings: LoreEditorSettings = LoreEditorSettings(topInset: 40, bottomInset: 80)
    ) async throws -> (NSWindow, LoreEditorController) {
        let controller = LoreEditorController()
        let night = theme == "night"
        let root = LoreEditor(
            text: .constant(text), controller: controller, settings: settings, links: Fixtures.links
        )
        .background(night ? Color(red: 0.11, green: 0.13, blue: 0.16) : Color(red: 0.95, green: 0.96, blue: 0.97))
        .coreTheme()
        .environment(\.colorScheme, night ? .dark : .light)
        .frame(width: Self.size.width, height: Self.size.height)
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: Self.size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: root)
        window.orderFrontRegardless()
        await run(0.3)
        let tv = try #require(controller.textView)
        if let caretAfter {
            let r = (tv.string as NSString).range(of: caretAfter)
            window.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: NSMaxRange(r), length: 0))
        }
        await run(0.5)
        return (window, controller)
    }

    private func run(_ seconds: Double) async {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func shot(_ window: NSWindow, _ name: String) async throws {
        await run(0.3)
        let view = try #require(window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        #expect(png.count > 20_000, "\(name) drew almost nothing")
        guard let folder = Self.folder else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
