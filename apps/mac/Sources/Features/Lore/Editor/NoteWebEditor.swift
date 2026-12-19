import AppKit
import SwiftUI
import WebKit

/// The web note editor's page, in one WKWebView kept for the app's life: notes swap documents in it, so only the
/// first note pays for loading the page. Loads `LoreEditor/editor.html` from the app bundle (built from
/// `packages/ts/editor`); the page reaches nothing outside it.
@MainActor
final class NoteEditorHost: NSObject {
    /// The one page every note editor shows. `preload()` it at launch so the first note opens at once.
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
    /// What to show again if WebKit's content process dies: the last document and theme sent.
    private var lastDocument: NoteEditorCommand?
    private var lastTheme: NoteEditorCommand?

    init(bundle: Bundle = .main) {
        let config = WKWebViewConfiguration()
        // Nothing is kept between launches: notes live in Core, not in WebKit's storage.
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        webView = NoteWebView(frame: CGRect(x: 0, y: 0, width: 720, height: 400), configuration: config)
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
        case .setDocument: lastDocument = command
        case .setTheme: lastTheme = command
        default: break
        }
        await ready()
        return try await webView.callAsyncJavaScript(
            "return window.lore.receive(json)", arguments: ["json": command.json], in: nil, contentWorld: .page)
    }

    func markdown() async throws -> String { try await send(.getMarkdown) as? String ?? "" }

    fileprivate func received(_ body: Any) {
        guard let event = NoteEditorEvent(body: body) else { return }
        if case .selection(let s) = event {
            webView.canUndo = s.canUndo
            webView.canRedo = s.canRedo
        }
        if case .ready = event, !isReady {
            isReady = true
            loadTime = ContinuousClock.now - started
            waiting.forEach { $0.resume() }
            waiting = []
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
        Task {
            for command in [lastTheme, lastDocument].compactMap({ $0 }) { _ = try? await send(command) }
        }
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

/// The web view as the app wants it: its own short context menu, and vertical scrolling handed to the app's scroll view
/// (the page is as tall as the note and never scrolls itself).
final class NoteWebView: WKWebView {
    /// WebKit's items that mean "a browser" (reload, open in a new window, download, inspect), never a note.
    private static let browserItems: Set<String> = [
        "WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
        "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierDownloadLinkedFile",
        "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierDownloadImage",
        "WKMenuItemIdentifierOpenFrameInNewWindow", "WKMenuItemIdentifierOpenMediaInNewWindow",
        "WKMenuItemIdentifierDownloadMedia", "WKMenuItemIdentifierInspectElement",
        "WKMenuItemIdentifierShowHideMediaControls",
        "WKMenuItemIdentifierToggleEnhancedFullScreen", "WKMenuItemIdentifierToggleFullScreen",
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
    @objc func undo(_ sender: Any?) { evaluateJavaScript("window.lore.editor.commands.undo()", completionHandler: nil) }
    @objc func redo(_ sender: Any?) { evaluateJavaScript("window.lore.editor.commands.redo()", completionHandler: nil) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): canUndo
        case #selector(redo(_:)): canRedo
        default: super.validateUserInterfaceItem(item)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // A wide table still scrolls sideways in the page; up and down is the app's.
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX), let next = nextResponder {
            next.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// A note in the web editor, as tall as its content: put it in the page's scroll view. One web view is shared, so show
/// one `NoteWebEditor` at a time.
struct NoteWebEditor: View {
    let noteID: String
    let markdown: String
    var theme: NoteEditorTheme
    var host: NoteEditorHost = .shared
    var onEvent: (NoteEditorEvent) -> Void = { _ in }
    @State private var height: CGFloat = 24

    var body: some View {
        Representable(noteID: noteID, markdown: markdown, theme: theme, host: host) { event in
            if case .height(let h) = event { height = max(24, h) }
            onEvent(event)
        }
        .frame(height: height)
    }

    private struct Representable: NSViewRepresentable {
        let noteID: String
        let markdown: String
        let theme: NoteEditorTheme
        let host: NoteEditorHost
        let onEvent: (NoteEditorEvent) -> Void

        final class Coordinator {
            var sent: (id: String, markdown: String)?
            var theme: NoteEditorTheme?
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
            let c = context.coordinator
            var commands: [NoteEditorCommand] = []
            if c.theme != theme {
                c.theme = theme
                commands.append(.setTheme(theme))
            }
            if c.sent?.id != noteID || c.sent?.markdown != markdown {
                c.sent = (noteID, markdown)
                commands.append(.setDocument(noteID: noteID, markdown: markdown))
            }
            guard !commands.isEmpty else { return }
            Task { @MainActor in for command in commands { _ = try? await host.send(command) } }
        }
    }
}
