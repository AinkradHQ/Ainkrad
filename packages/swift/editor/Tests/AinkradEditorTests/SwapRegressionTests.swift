import AinkradUI
import AppKit
import Observation
import SwiftUI
import Testing

@testable import AinkradEditor

/// Ahmed's crash (2026-12-19): the page's whole text replaced from outside (another note, today's note, a pending body,
/// a merge) while the caret sat far into the old text, then drawn. Played in a real window off the screen.
@MainActor
@Suite(.serialized)
struct SwapRegressionTests {
    @MainActor @Observable final class Page {
        var text: String
        init(_ text: String) { self.text = text }
    }

    private struct Host: View {
        let page: Page
        let controller: LoreEditorController
        var body: some View {
            LoreEditor(
                text: Binding(get: { page.text }, set: { page.text = $0 }), controller: controller,
                settings: LoreEditorSettings(topInset: 40, bottomInset: 80), links: Fixtures.links
            )
            .coreTheme()
            .frame(width: 1000, height: 700)
        }
    }

    private func run(_ seconds: Double) async {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func swappingTheWholeTextWhileTheCaretIsDeepInTheOldOneDraws() async throws {
        let page = Page(Fixtures.release)
        let controller = LoreEditorController()
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 1000, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(page: page, controller: controller))
        window.orderFrontRegardless()
        defer {
            window.contentView = nil
            window.close()
        }
        await run(0.3)
        let tv = try #require(controller.textView)
        window.makeFirstResponder(tv)
        let short = "# Short\nOne line."
        for step in 0..<6 {
            // The caret on the last lines: they show their Markdown.
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            window.display()
            page.text = step.isMultiple(of: 2) ? short : Fixtures.release + "\nmore \(step)"
            await run(0.15)
            window.display()
            #expect(tv.string == page.text)
            #expect(rangesFit(tv), "step \(step): a decoration reaches past the text")
        }
        // Typing at the end, then the text replaced by a merge that is shorter, with the caret still at the end.
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.insertText("\n- [ ] typed", replacementRange: tv.selectedRange())
        window.display()
        page.text = "# Merged\n```sh\nls\n```\n> quote"
        await run(0.15)
        window.display()
        #expect(tv.string == page.text && rangesFit(tv))
    }

    /// The read-only diff (line wells) swapped from a long version to a short one.
    @Test func swappingADiffDraws() async throws {
        let page = Page(Fixtures.release)
        let controller = LoreEditorController()
        var wells: [Int: LoreLineWell] = [:]
        for i in 0..<40 { wells[i] = i.isMultiple(of: 2) ? .added : .removed }
        let root = LoreEditor(
            text: Binding(get: { page.text }, set: { page.text = $0 }), controller: controller,
            settings: LoreEditorSettings(editable: false, lineWells: wells), links: Fixtures.links
        ).coreTheme().frame(width: 1000, height: 700)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 1000, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: root)
        window.orderFrontRegardless()
        defer {
            window.contentView = nil
            window.close()
        }
        await run(0.3)
        let tv = try #require(controller.textView)
        tv.scrollToEndOfDocument(nil)
        window.display()
        page.text = "# Short\n- one"
        await run(0.15)
        window.display()
        #expect(rangesFit(tv))
    }

    /// Every range the drawing uses lies inside the text (a range past its end is what threw).
    private func rangesFit(_ tv: EditorTextView) -> Bool {
        let length = (tv.string as NSString).length
        let ranges: [NSRange] =
            tv.lineWellDecorations.map(\.range)
            + tv.decorations.map { decoration in
                switch decoration {
                case .codePanel(let r, _), .quote(let r), .row(let r), .checkbox(let r, _, _), .bullet(let r, _),
                    .rule(let r), .image(let r, _, _, _), .inlineCode(let r):
                    r
                }
            }
        return ranges.allSatisfy { NSMaxRange($0) <= length }
    }
}
