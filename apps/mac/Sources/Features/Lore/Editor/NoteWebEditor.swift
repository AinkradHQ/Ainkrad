import AppKit
import SwiftUI
import WebKit

/// The web note editor's page, in one WKWebView kept for the app's life: notes swap documents in it, so only the
/// first note pays for loading the page. Loads `LoreEditor/editor.html` from the app bundle (built from
/// `packages/ts/editor`); the page reaches nothing outside it but https pictures.
@MainActor
final class NoteEditorHost: NSObject {
    /// The one page every note shows. `preload()` it at launch so the first note opens at once.
    static let shared = NoteEditorHost()

    let webView: NoteWebView
    /// Every page event, on the main actor. The editor view on screen sets it.
    var onEvent: ((NoteEditorEvent) -> Void)?
    /// From `init` to the page's `ready`: the cost of the first load.
    private(set) var loadTime: Duration?
    private(set) var isReady = false

    private let started = ContinuousClock.now
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let page: URL?
    /// Commands go in order, one after the other.
    private var queue: Task<Void, Never>?
    /// What to show again if WebKit's content process dies: the theme, the notes and the document last sent.
    private var restore: [String: NoteEditorCommand] = [:]

    init(bundle: Bundle = .main) {
        let config = WKWebViewConfiguration()
        // Nothing is kept between launches: notes live in Core, not in WebKit's storage.
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        webView = NoteWebView(frame: CGRect(x: 0, y: 0, width: 720, height: 600), configuration: config)
        page = bundle.url(forResource: "editor", withExtension: "html", subdirectory: "LoreEditor")
        super.init()
        config.userContentController.add(WeakHandler(self), name: NoteEditorBridge.handlerName)
        // Transparent: the page sits on the app's own surface.
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = .clear
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
        webView.allowsLinkPreview = false
        webView.navigationDelegate = self
        load()
    }

    /// Starts the page loading, if `shared` hasn't been touched yet.
    static func preload() { _ = shared }

    private func load() {
        guard let page else { return assertionFailure("LoreEditor/editor.html is missing from the bundle") }
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    func ready() async {
        if isReady { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Sends a command once the page is ready; returns what the page answered (`getMarkdown`'s text).
    @discardableResult
    func send(_ command: NoteEditorCommand) async throws -> Any? {
        switch command {
        case .setDocument: restore["document"] = command
        case .setTheme: restore["theme"] = command
        case .setNotes: restore["notes"] = command
        default: break
        }
        await ready()
        return try await webView.callAsyncJavaScript(
            "return window.lore.receive(json)", arguments: ["json": command.json], in: nil, contentWorld: .page)
    }

    /// Sends commands after every one queued before them, without waiting.
    func enqueue(_ commands: [NoteEditorCommand]) {
        guard !commands.isEmpty else { return }
        let before = queue
        queue = Task {
            await before?.value
            for command in commands { _ = try? await send(command) }
        }
    }

    func markdown() async throws -> String { try await send(.getMarkdown) as? String ?? "" }

    fileprivate func received(_ body: Any) {
        guard let event = NoteEditorEvent(body: body) else { return }
        switch event {
        case .ready where !isReady:
            isReady = true
            loadTime = ContinuousClock.now - started
            waiting.forEach { $0.resume() }
            waiting = []
        case .history(let undo, let redo):
            webView.canUndo = undo
            webView.canRedo = redo
        default: break
        }
        onEvent?(event)
    }
}

extension NoteEditorHost: WKNavigationDelegate {
    /// Only the editor's own page loads. A link the page didn't handle opens in the person's browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if let url = action.request.url, url.isFileURL, url.path == page?.path { return .allow }
        if action.navigationType == .linkActivated, let url = action.request.url,
            ["http", "https"].contains(url.scheme)
        {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    /// WebKit's content process can be killed under memory pressure: load the page again and put the note back.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        load()
        enqueue(["theme", "notes", "document"].compactMap { restore[$0] })
    }
}

/// Holds the host weakly: WebKit keeps its message handlers for the web view's life.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var host: NoteEditorHost?
    init(_ host: NoteEditorHost) { self.host = host }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        host?.received(message.body)
    }
}

/// The web view as the app wants it: its own short context menu, and the Edit menu's Undo and Redo on the editor's
/// history.
final class NoteWebView: WKWebView {
    /// WebKit's items that mean "a browser" (reload, open a link, open in a new window, download, inspect), never a
    /// note. Open Link does nothing here (its navigation is cancelled): ⌘-click opens a link.
    static let browserItems: Set<String> = [
        "WKMenuItemIdentifierReload", "WKMenuItemIdentifierOpenLink", "WKMenuItemIdentifierGoBack",
        "WKMenuItemIdentifierGoForward",
        "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierDownloadLinkedFile",
        "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierDownloadImage",
        "WKMenuItemIdentifierOpenFrameInNewWindow", "WKMenuItemIdentifierOpenMediaInNewWindow",
        "WKMenuItemIdentifierDownloadMedia", "WKMenuItemIdentifierInspectElement",
        "WKMenuItemIdentifierShowHideMediaControls", "WKMenuItemIdentifierToggleEnhancedFullScreen",
        "WKMenuItemIdentifierToggleFullScreen",
    ]

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        for item in menu.items where Self.browserItems.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
        // No separator left first, last or doubled after the removals.
        while menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        for (i, item) in menu.items.enumerated().reversed()
        where item.isSeparatorItem && i > 0 && menu.items[i - 1].isSeparatorItem {
            menu.removeItem(at: i)
        }
        super.willOpenMenu(menu, with: event)
    }

    /// Kept from the page's `state` events, for the Edit menu.
    var canUndo = false
    var canRedo = false

    // Edit ▸ Undo and Redo run the editor's own history, never WebKit's: WebKit's would rewrite the page behind
    // ProseMirror's back. (⌘Z and ⇧⌘Z typed in the page never get here: the page takes them first.)
    @objc func undo(_ sender: Any?) {
        evaluateJavaScript("window.lore.editor.commands.undo()", completionHandler: nil)
    }
    @objc func redo(_ sender: Any?) {
        evaluateJavaScript("window.lore.editor.commands.redo()", completionHandler: nil)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): canUndo
        case #selector(redo(_:)): canRedo
        default: super.validateUserInterfaceItem(item)
        }
    }
}

/// History's diff for the page: a version's Markdown, and which of its lines (from 0) were added or removed.
struct NoteEditorDiff: Equatable {
    var markdown: String
    var added: [Int]
    var removed: [Int]
}

/// The note in the web editor, filling the page (the page scrolls itself, with no scroll bar). One web view is shared,
/// so show one `NoteWebEditor` at a time.
struct NoteWebEditor: NSViewRepresentable {
    let noteID: String
    let markdown: String
    var theme: NoteEditorTheme
    var notes: [NoteEditorNote] = []
    /// History's version, read-only, instead of the note.
    var diff: NoteEditorDiff?
    var host: NoteEditorHost = .shared
    var onEvent: (NoteEditorEvent) -> Void = { _ in }
    /// Commands that go right behind a note's document, in the same queue (Rename's title selection).
    var afterDocument: (String) -> [NoteEditorCommand] = { _ in [] }

    final class Coordinator {
        var document: (id: String, markdown: String)?
        var theme: NoteEditorTheme?
        var notes: [NoteEditorNote]?
        var diff: NoteEditorDiff?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        host.webView.removeFromSuperview()
        host.webView.frame = box.bounds
        host.webView.autoresizingMask = [.width, .height]
        box.addSubview(host.webView)
        return box
    }

    func updateNSView(_ box: NSView, context: Context) {
        host.onEvent = onEvent
        if host.webView.superview !== box {
            host.webView.removeFromSuperview()
            host.webView.frame = box.bounds
            box.addSubview(host.webView)
        }
        let c = context.coordinator
        var commands: [NoteEditorCommand] = []
        if c.theme != theme {
            c.theme = theme
            commands.append(.setTheme(theme))
        }
        if c.notes != notes {
            c.notes = notes
            commands.append(.setNotes(notes))
        }
        let newDocument = c.document?.id != noteID || c.document?.markdown != markdown
        if newDocument {
            c.document = (noteID, markdown)
            commands.append(.setDocument(noteID: noteID, markdown: markdown))
            commands += afterDocument(noteID)
        }
        // A new document puts the note back on the page: a version being looked at goes on top again.
        if c.diff != diff || (newDocument && diff != nil) {
            c.diff = diff
            commands.append(
                diff.map { .showDiff(markdown: $0.markdown, added: $0.added, removed: $0.removed) } ?? .clearDiff)
        }
        host.enqueue(commands)
    }
}
