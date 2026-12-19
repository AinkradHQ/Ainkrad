import AppKit
import Foundation
import Testing
import WebKit

@testable import AinkradMac

/// The web note editor through its bridge, in a real WKWebView off the screen: Markdown in and out unchanged, the caret
/// and Undo kept across an outside change, typing through the input method (Japanese marked text, Arabic), ⌘Z and the
/// Edit menu's Undo. With `AINKRAD_EDITOR_SHOTS` set, also pictures of a note with every block, night and day, and the
/// load timings, in that folder.
@MainActor
@Suite(.serialized)
struct NoteWebEditorTests {
    nonisolated static let shots = ProcessInfo.processInfo.environment["AINKRAD_EDITOR_SHOTS"]

    static let picture =
        "data:image/svg+xml;base64,"
        + Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="480" height="96"><defs><linearGradient id="g" x2="1">\
            <stop offset="0" stop-color="#3b6fd8"/><stop offset="1" stop-color="#8ec5ff"/></linearGradient></defs>\
            <rect width="480" height="96" rx="8" fill="url(#g)"/></svg>
            """.utf8
        ).base64EncodedString()

    static let sample = """
        ---
        tags: [release, spike]
        unknown: kept as is
        ---
        # Release notes

        A paragraph with **bold**, *italic*, ~~strike~~, `code`, a [link](https://example.com), \
        <span data-color="red">red</span> and <span data-color="blue">blue</span> text, and a link to [[Roadmap]].

        ## Tasks

        - [x] Ship the spike
        - [ ] Build the slash menu
          - [ ] Nested task

        ### Lists

        - Bullet one
        - Bullet two
          1. Nested number
          2. Another

        1. First
        2. Second

        <details>
        <summary>Toggle title</summary>

        Hidden body text.

        </details>

        > A quote, plainly.

        > [!tip]
        > A callout with a tip.

        > [!warning]
        > Mind the gap.

        ```swift
        let note = Note(title: "Hello")
        print(note)
        ```

        ---

        | Block | Markdown |
        | --- | --- |
        | Toggle | `<details>` |
        | Callout | `> [!note]` |

        ![A picture](\(picture))

        مرحبا بالعالم — العربية من اليمين إلى اليسار.

        日本語のテキストも大丈夫です。

        """

    /// The first page this test process loads pays WebKit's cold start (its framework, GPU and networking processes).
    static var coldLoad: Duration?

    private func makeHost() -> NoteEditorHost {
        let host = NoteEditorHost()
        if Self.coldLoad == nil {
            Task {
                await host.ready()
                Self.coldLoad = host.loadTime
            }
        }
        return host
    }

    private func settle(_ ms: Int = 150) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private func js(_ host: NoteEditorHost, _ script: String) async throws -> Any? {
        try await host.webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
    }

    /// The host's web view in a borderless window off the screen, first responder, as a note on screen would be.
    private func window(_ host: NoteEditorHost, night: Bool = true, height: CGFloat = 1400) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 760, height: height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        window.backgroundColor =
            night ? NSColor(red: 0.1, green: 0.16, blue: 0.29, alpha: 1) : NSColor(white: 0.95, alpha: 1)
        host.webView.frame = CGRect(x: 20, y: 20, width: 720, height: height - 40)
        window.contentView?.addSubview(host.webView)
        window.orderFrontRegardless()
        window.makeFirstResponder(host.webView)
        return window
    }

    @Test func markdownComesBackUnchangedThroughTheBridge() async throws {
        let host = makeHost()
        try await host.send(.setDocument(noteID: "a", markdown: Self.sample))
        #expect(try await host.markdown() == Self.sample)
        // And no edit was reported for a document only set.
        var changed = false
        host.onEvent = { if case .changed = $0 { changed = true } }
        await settle(400)
        #expect(!changed)
    }

    @Test func theSameNoteKeepsTheCaretAndUndo() async throws {
        let host = makeHost()
        let win = window(host)
        defer { win.close() }
        try await host.send(.setDocument(noteID: "n", markdown: "# Title\n\nFirst paragraph.\n"))
        try await host.send(.focus(atEnd: true))
        try await host.send(.insertText(" Typed."))
        // Sent to Swift (the page waits 250 ms after the last key).
        await settle(400)
        let caret = try await js(host, "return window.lore.editor.state.selection.from") as? Int
        // The note changes elsewhere (another Mac): a block is added at the end.
        try await host.send(
            .setDocument(noteID: "n", markdown: "# Title\n\nFirst paragraph. Typed.\n\nFrom elsewhere.\n"))
        #expect(try await js(host, "return window.lore.editor.state.selection.from") as? Int == caret)
        // Undo takes back the typing, not the outside change.
        _ = try await js(host, "window.lore.editor.commands.undo()")
        #expect(try await host.markdown() == "# Title\n\nFirst paragraph.\n\nFrom elsewhere.\n")
        // Typing the app hasn't had yet is never replaced by a change from elsewhere: it goes to the app first
        // (Core merges the two), and the page keeps it.
        var sent: String?
        host.onEvent = { if case .changed(_, let md, _) = $0 { sent = md } }
        try await host.send(.focus(atEnd: true))
        try await host.send(.insertText(" More."))
        try await host.send(.setDocument(noteID: "n", markdown: "# Title\n\nReplaced elsewhere.\n"))
        #expect(try await host.markdown().contains("More."))
        #expect(sent?.contains("More.") == true)
        // Another note starts with its own, empty, Undo.
        try await host.send(.setDocument(noteID: "other", markdown: "Other\n"))
        #expect(try await js(host, "return window.lore.editor.can().undo()") as? Bool == false)
    }

    /// The old editor's swap regression, in the web editor: typing not yet sent when another note opens goes to the
    /// note it was typed in, and never into the next one.
    @Test func switchingNotesSendsTheLastNotesTypingFirst() async throws {
        let host = makeHost()
        let win = window(host)
        defer { win.close() }
        var changes: [(String, String)] = []
        host.onEvent = { if case .changed(let id, let md, _) = $0 { changes.append((id, md)) } }
        try await host.send(.setDocument(noteID: "a", markdown: "# A\n\nFirst.\n"))
        try await host.send(.focus(atEnd: true))
        try await host.send(.insertText(" Typed in A."))
        try await host.send(.setDocument(noteID: "b", markdown: "# B\n\nSecond.\n"))
        await settle(400)
        #expect(changes.count == 1)
        #expect(changes.first?.0 == "a" && changes.first?.1 == "# A\n\nFirst. Typed in A.\n")
        #expect(try await host.markdown() == "# B\n\nSecond.\n")
    }

    @Test func typingThroughTheInputMethod() async throws {
        let host = makeHost()
        let win = window(host)
        defer { win.close() }
        try await host.send(.setDocument(noteID: "ime", markdown: "Start\n"))
        try await host.send(.focus(atEnd: true))
        await settle()
        let input = try #require(host.webView as Any as? any NSTextInputClient)
        let none = NSRange(location: NSNotFound, length: 0)
        // Japanese: marked (composing) text, then the chosen kanji replaces it.
        input.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
        await settle()
        input.insertText("日本", replacementRange: none)
        await settle()
        // Arabic, right to left, in its own paragraph.
        try await host.send(.insertMarkdown("\n\nمرحبا"))
        input.insertText(" بالعالم", replacementRange: none)
        await settle()
        let md = try await host.markdown()
        #expect(md.hasPrefix("Start日本"))
        #expect(!md.contains("にほん"))
        #expect(md.contains("مرحبا بالعالم"))
    }

    @Test func commandZAndTheEditMenuUndoTheEditor() async throws {
        let host = makeHost()
        let win = window(host)
        defer { win.close() }
        try await host.send(.setDocument(noteID: "u", markdown: "Start\n"))
        try await host.send(.focus(atEnd: true))
        await settle()
        let input = try #require(host.webView as Any as? any NSTextInputClient)
        input.insertText(" one", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(300)
        #expect(try await host.markdown() == "Start one\n")
        // ⌘Z as a key press reaches the page, which runs ProseMirror's history.
        let z = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: win.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z",
                isARepeat: false, keyCode: 6))
        _ = host.webView.performKeyEquivalent(with: z)
        await settle(300)
        #expect(try await host.markdown() == "Start\n")
        // Edit ▸ Redo, then Edit ▸ Undo, as the menu sends them.
        #expect(NSApp.sendAction(#selector(NoteWebView.redo(_:)), to: host.webView, from: nil))
        await settle(300)
        #expect(try await host.markdown() == "Start one\n")
        #expect(NSApp.sendAction(#selector(NoteWebView.undo(_:)), to: host.webView, from: nil))
        await settle(300)
        #expect(try await host.markdown() == "Start\n")
    }

    @Test(.enabled(if: shots != nil)) func picturesAndTimings() async throws {
        let folder = URL(fileURLWithPath: try #require(Self.shots))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var log: [String] = []
        let clock = ContinuousClock()

        if let cold = Self.coldLoad { log.append("first page in this process (cold WebKit): ready after \(cold)") }
        // A fresh web view (its own content process) in a warm WebKit, twice, then note switches in one ready page.
        for name in ["new page", "another new page"] {
            let start = clock.now
            let host = makeHost()
            await host.ready()
            log.append("\(name): ready after \(clock.now - start)")
        }
        let host = makeHost()
        await host.ready()
        for (i, size) in [1, 20].enumerated() {
            let md = String(repeating: String(Self.sample.split(separator: "---\n", maxSplits: 2).last!), count: size)
            let start = clock.now
            try await host.send(.setDocument(noteID: "switch-\(i)", markdown: md))
            _ = try await host.markdown()
            log.append("switch to a \(md.utf8.count) byte note and read it back: \(clock.now - start)")
        }

        for night in [true, false] {
            let page = makeHost()
            let win = window(page, night: night, height: 1900)
            defer { win.close() }
            try await page.send(
                .setTheme(NoteEditorTheme(night: night, fontSize: 15, spellCheck: true, accent: .controlAccentColor)))
            try await page.send(.setDocument(noteID: "shot", markdown: Self.sample))
            await WindowShot.stillPage(page)
            _ = try await js(
                page, "document.querySelector('.tgl')?.dispatchEvent(new MouseEvent('mousedown', { bubbles: true }))")
            await settle(600)
            #expect(
                try await js(page, "return document.querySelector('.tg').classList.contains('open')")
                    as? Bool == true)
            #expect(
                try await js(page, "return document.querySelector('.doc img[src^=data]')?.naturalWidth ?? 0") as? Int
                    == 480)
            let tall =
                try await js(page, "return Math.min(document.documentElement.scrollHeight, innerHeight)") as? Double
                ?? 0
            let config = WKSnapshotConfiguration()
            config.rect = CGRect(x: 0, y: 0, width: page.webView.bounds.width, height: tall + 16)
            let picture = try await page.webView.takeSnapshot(configuration: config)
            // The page is transparent: draw it on the window's colour, as the app draws it on its glass.
            let size = config.rect.size
            let image = NSImage(size: size)
            image.lockFocus()
            win.backgroundColor.setFill()
            CGRect(origin: .zero, size: size).fill()
            picture.draw(in: CGRect(origin: .zero, size: size))
            image.unlockFocus()
            let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try rep.representation(using: .png, properties: [:])?.write(
                to: folder.appending(path: "editor-every-block-\(night ? "night" : "day").png"))
        }
        try (log.joined(separator: "\n") + "\n").write(
            to: folder.appending(path: "timings.txt"), atomically: true, encoding: .utf8)
    }
}
