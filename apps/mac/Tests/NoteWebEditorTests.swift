import AppKit
import Foundation
import Testing
import WebKit

@testable import AinkradMac

/// The web note editor through its bridge, in a real WKWebView off the screen: Markdown in and out unchanged, the caret
/// and Undo kept across an outside change, typing through the input method (Japanese marked text, Arabic), ⌘Z and the
/// Edit menu's Undo. With `AINKRAD_SHOTS` set, also pictures of a note with every block, night and day, and the
/// load timings, in that folder.
@MainActor
@Suite(.serialized)
struct NoteWebEditorTests {
    nonisolated static let shots = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]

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
            let start = ContinuousClock.now
            Task {
                await host.ready()
                Self.coldLoad = ContinuousClock.now - start
            }
        }
        return host
    }

    /// The caret at the end of the note, as a click there would put it.
    private func end(_ host: NoteEditorHost) async throws {
        _ = try await js(
            host,
            "const e = window.lore.editor; e.view.focus(); e.commands.setTextSelection(e.state.doc.content.size - 1)")
    }

    /// Typed, through the input method as keys are.
    private func type(_ host: NoteEditorHost, _ text: String) throws {
        let input = try #require(host.webView as Any as? any NSTextInputClient)
        input.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func settle(_ ms: Int = 150) async { try? await Task.sleep(for: .milliseconds(ms)) }

    /// The page's selection once it reads `expected`, or what it reads after `seconds`: a busy CI runner can take longer
    /// than a fixed wait to apply a document and the command queued behind it.
    private func selection(_ host: NoteEditorHost, becomes expected: String, within seconds: Double = 3) async throws
        -> String?
    {
        var text: String?
        for _ in 0..<Int(seconds * 20) {
            text = try await js(host, "return window.getSelection().toString()") as? String
            if text == expected { break }
            await settle(50)
        }
        return text
    }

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
        try await end(host)
        _ = try await js(host, "window.lore.editor.commands.insertContent(' Typed.')")
        // Sent to Swift (the page waits 250 ms after the last key).
        await settle(400)
        let caret = try await js(host, "return window.lore.editor.state.selection.from") as? Int
        // The note changes elsewhere (another Mac): a block is added at the end.
        try await host.send(
            .setDocument(noteID: "n", markdown: "# Title\n\nFirst paragraph. Typed.\n\nFrom elsewhere.\n"))
        #expect(try await js(host, "return window.lore.editor.state.selection.from") as? Int == caret)
        // Undo takes back the typing, not the outside change.
        _ = try await js(host, "window.lore.editor.commands.undo()")
        let undone = try await host.markdown()
        #expect(undone == "# Title\n\nFirst paragraph.\n\nFrom elsewhere.\n")
        // Typing the app hasn't had yet is never replaced by a change from elsewhere: it goes to the app first
        // (Core merges the two), and the page keeps it.
        var sent: String?
        host.onEvent = { if case .changed(_, let md, _) = $0 { sent = md } }
        try await end(host)
        _ = try await js(host, "window.lore.editor.commands.insertContent(' More.')")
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
        try await end(host)
        try type(host, " Typed in A.")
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
        try await end(host)
        await settle()
        let input = try #require(host.webView as Any as? any NSTextInputClient)
        let none = NSRange(location: NSNotFound, length: 0)
        // Japanese: marked (composing) text, then the chosen kanji replaces it.
        input.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
        await settle()
        input.insertText("日本", replacementRange: none)
        await settle()
        // Arabic, right to left, in its own paragraph.
        _ = try await js(host, "window.lore.editor.chain().splitBlock().insertContent('مرحبا').run()")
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
        try await end(host)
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

    /// The right-click menu keeps no browser item, Open Link included: run on a real menu with WebKit's identifiers.
    @Test func theContextMenuDropsTheBrowsersItems() throws {
        let host = makeHost()
        let menu = NSMenu()
        for id in ["WKMenuItemIdentifierOpenLink", "WKMenuItemIdentifierReload", "WKMenuItemIdentifierCopy"] {
            let item = NSMenuItem(title: id, action: nil, keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier(id)
            menu.addItem(item)
            menu.addItem(.separator())
        }
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        host.webView.willOpenMenu(menu, with: event)
        #expect(menu.items.map(\.title) == ["WKMenuItemIdentifierCopy"])
    }

    /// Only the page itself loads; a clicked web or mail link opens outside, anything else nowhere.
    @Test func navigationStaysOnThePage() {
        let page = URL(fileURLWithPath: "/app/LoreEditor/editor.html")
        #expect(NoteEditorHost.policy(for: page, clicked: false, page: page) == (true, nil))
        let web = URL(string: "https://example.com/a")!
        #expect(NoteEditorHost.policy(for: web, clicked: true, page: page) == (false, web))
        let mail = URL(string: "mailto:a@example.com")!
        #expect(NoteEditorHost.policy(for: mail, clicked: true, page: page) == (false, mail))
        #expect(NoteEditorHost.policy(for: web, clicked: false, page: page) == (false, nil))
        #expect(
            NoteEditorHost.policy(for: URL(fileURLWithPath: "/etc/hosts"), clicked: true, page: page) == (false, nil))
        #expect(
            NoteEditorHost.policy(for: URL(string: "javascript:alert(1)"), clicked: true, page: page) == (false, nil))
    }

    /// WebKit keeps its message handler for the web view's life: the handler must not keep the host alive.
    @Test func theMessageHandlerDoesNotKeepTheHost() {
        weak var gone: NoteEditorHost?
        var handler: WeakHandler?
        do {
            let host = NoteEditorHost()
            handler = WeakHandler(host)
            gone = host
        }
        #expect(gone == nil)
        #expect(handler?.host == nil)
    }

    /// WebKit's content process can be killed: the page comes back with the theme, the note and History's diff.
    @Test func aKilledPageComesBackAsItWas() async throws {
        let host = makeHost()
        try await host.send(.setDocument(noteID: "k", markdown: "# Kept\n\nBody.\n"))
        try await host.send(.showDiff(markdown: "# Kept\n\nOld.\n", added: [], removed: [2]))
        host.webViewWebContentProcessDidTerminate(host.webView)
        #expect(!host.isReady)
        await host.ready()
        await settle(300)
        #expect(try await js(host, "return document.body.classList.contains('diffing')") as? Bool == true)
        try await host.send(.clearDiff)
        #expect(try await host.markdown() == "# Kept\n\nBody.\n")
    }

    /// A page that speaks another bridge version is said so (Lore then takes no edits from it).
    @Test func anotherBridgeVersionIsNoticed() {
        let host = makeHost()
        host.received(["type": "ready", "protocol": NoteEditorBridge.protocolVersion + 1])
        #expect(host.incompatible)
    }

    /// A command for a note whose document isn't on the page yet waits for it, then goes right behind it; one for a
    /// note left behind never goes.
    @Test func aCommandForTheNextNoteWaitsForItsDocument() async throws {
        let host = makeHost()
        let win = window(host)
        defer { win.close() }
        host.enqueue([.setDocument(noteID: "a", markdown: "# Ay\n\nFirst.\n")])
        host.enqueue(.selectTitle, afterDocument: "c")
        host.enqueue(.selectTitle, afterDocument: "b")
        await settle()
        #expect(try await js(host, "return window.getSelection().toString()") as? String == "")
        host.enqueue([.setDocument(noteID: "b", markdown: "# Bee\n\nSecond.\n")])
        #expect(try await selection(host, becomes: "Bee") == "Bee")
        host.enqueue([.setDocument(noteID: "c", markdown: "# Sea\n")])
        await settle(300)
        #expect(try await js(host, "return window.getSelection().toString()") as? String != "Sea")
    }
}
