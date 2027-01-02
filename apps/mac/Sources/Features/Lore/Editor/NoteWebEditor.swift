import AppKit
import SwiftUI
import WebKit

/// The web note editor's page, in one WKWebView kept for the app's life: notes swap documents in it, so only the
/// first note pays for loading the page. Loads `LoreEditor/editor.html` from the app bundle (built from
/// `packages/ts/editor`); the page reaches nothing outside it but https pictures.
@MainActor
final class NoteEditorHost: NSObject {
    /// The one page every note shows, made on first use. `preload()` it at launch so the first note opens at once.
    static var shared: NoteEditorHost {
        if let made { return made }
        let host = NoteEditorHost()
        made = host
        return host
    }
    /// The page, once made: quitting never makes one just to ask it.
    private(set) static var made: NoteEditorHost?

    let webView: NoteWebView
    /// Every page event, on the main actor. The editor view on screen sets it.
    var onEvent: ((NoteEditorEvent) -> Void)?
    private(set) var isReady = false
    /// The page holds typing it hasn't sent yet (its 250 ms pause): from its `typing` event until its `changed`.
    private(set) var holdsTyping = false
    /// The bridge version the page said it speaks (`ready`); nil until it has.
    private(set) var pageProtocol: Int?
    /// The page speaks another bridge version than this build: Lore takes no edits from it (`LoreModel.pageMismatch`).
    var incompatible: Bool { pageProtocol.map { $0 != NoteEditorBridge.protocolVersion } ?? false }
    /// Opens a link outside the app (the person's browser or mail).
    var openOutside: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let page: URL?
    /// Commands go in order, one after the other.
    private var queue: Task<Void, Never>?
    /// The note whose document was sent last, and commands waiting for another note's document to be sent first.
    private(set) var documentID: String?
    private var waitingFor: [String: [NoteEditorCommand]] = [:]
    /// What to show again if WebKit's content process dies: the theme, the notes, the document and History's diff.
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
        webView.commands = { [weak self] in self?.enqueue([$0]) }
        load()
    }

    /// Starts the page loading, if `shared` hasn't been touched yet.
    static func preload() { _ = shared }
    /// How long after launch `preload()` runs: after the window's first frames.
    static let preloadDelay = Duration.seconds(3)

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
        case .showDiff: restore["diff"] = command
        case .clearDiff: restore["diff"] = nil
        default: break
        }
        await ready()
        return try await webView.callAsyncJavaScript(
            "return window.lore.receive(json)", arguments: ["json": command.json], in: nil, contentWorld: .page)
    }

    /// Sends `command` right behind note `id`'s document: at once when that document is the page's already, else as
    /// soon as it is sent (a new note's focus, before SwiftUI has drawn its page). Nil: at once.
    func enqueue(_ command: NoteEditorCommand, afterDocument id: String?) {
        if let id, id != documentID {
            waitingFor[id, default: []].append(command)
        } else {
            enqueue([command])
        }
    }

    /// Sends commands after every one queued before them, without waiting.
    func enqueue(_ batch: [NoteEditorCommand]) {
        var commands: [NoteEditorCommand] = []
        for command in batch {
            commands.append(command)
            guard case .setDocument(let id, _, _) = command else { continue }
            documentID = id
            // What waited for this note goes right behind it; what waited for a note left behind never goes.
            commands += waitingFor[id] ?? []
            waitingFor = [:]
        }
        guard !commands.isEmpty else { return }
        let before = queue
        queue = Task {
            await before?.value
            for command in commands { _ = try? await send(command) }
        }
    }

    /// The page's Markdown as it is now, typing not yet sent included (before Ainkrad quits).
    func markdown() async throws -> String { try await send(.getMarkdown) as? String ?? "" }

    /// Links that leave the app: the web, and mail. Everything else a page link names stays put.
    static func opensOutside(_ url: URL) -> Bool { ["http", "https", "mailto"].contains(url.scheme?.lowercased()) }

    /// What the page may load: only its own file. A link clicked in it opens outside when it may (`opensOutside`).
    static func policy(for url: URL?, clicked: Bool, page: URL?) -> (allow: Bool, outside: URL?) {
        if let url, url.isFileURL, url.path == page?.path { return (true, nil) }
        if clicked, let url, opensOutside(url) { return (false, url) }
        return (false, nil)
    }

    func received(_ body: Any) {
        guard let event = NoteEditorEvent(body: body) else { return }
        switch event {
        case .ready(let version) where !isReady:
            isReady = true
            pageProtocol = version
            waiting.forEach { $0.resume() }
            waiting = []
        case .history(let undo, let redo):
            webView.canUndo = undo
            webView.canRedo = redo
        case .typing(let holding): holdsTyping = holding
        case .changed: holdsTyping = false
        default: break
        }
        onEvent?(event)
    }
}

extension NoteEditorHost: WKNavigationDelegate {
    /// Only the editor's own page loads. A link the page didn't handle opens in the person's browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let decision = Self.policy(
            for: action.request.url, clicked: action.navigationType == .linkActivated, page: page)
        if let outside = decision.outside { openOutside(outside) }
        return decision.allow ? .allow : .cancel
    }

    /// WebKit's content process can be killed under memory pressure: load the page again and put the note back.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        holdsTyping = false
        load()
        enqueue(["theme", "notes", "document", "diff"].compactMap { restore[$0] })
    }
}

/// Holds the host weakly: WebKit keeps its message handlers for the web view's life.
@MainActor
final class WeakHandler: NSObject, WKScriptMessageHandler {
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

    /// Where Edit ▸ Undo and Redo go: the page's command queue (`NoteEditorHost.enqueue`).
    var commands: (NoteEditorCommand) -> Void = { _ in }

    // Edit ▸ Undo and Redo run the editor's own history, never WebKit's: WebKit's would rewrite the page behind
    // ProseMirror's back. (⌘Z and ⇧⌘Z typed in the page never get here: the page takes them first.)
    @objc func undo(_ sender: Any?) { commands(.undo) }
    @objc func redo(_ sender: Any?) { commands(.redo) }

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
    /// The Core version `markdown` derives from.
    var version = 0
    var theme: NoteEditorTheme
    var notes: [NoteEditorNote] = []
    /// History's version, read-only, instead of the note.
    var diff: NoteEditorDiff?
    var host: NoteEditorHost = .shared
    var onEvent: (NoteEditorEvent) -> Void = { _ in }
    /// Commands that go right behind a note's document, in the same queue (Rename's title selection).
    var afterDocument: (String) -> [NoteEditorCommand] = { _ in [] }

    final class Coordinator {
        var document: (id: String, markdown: String, version: Int)?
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
        // A save that lands sends the document again (its version moved), and the page drops the diff for it.
        let sent = newDocument || c.document?.version != version
        if sent {
            c.document = (noteID, markdown, version)
            commands.append(.setDocument(noteID: noteID, markdown: markdown, version: version))
            commands += afterDocument(noteID)
        }
        // A document puts the note back on the page: a version being looked at goes on top again.
        if c.diff != diff || (sent && diff != nil) {
            c.diff = diff
            commands.append(
                diff.map { .showDiff(markdown: $0.markdown, added: $0.added, removed: $0.removed) } ?? .clearDiff)
        }
        host.enqueue(commands)
    }
}
