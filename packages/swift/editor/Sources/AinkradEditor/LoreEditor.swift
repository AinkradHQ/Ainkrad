import AinkradUI
import AppKit
import SwiftUI

/// A diff well behind one line (History shows a version's changes in the page).
public enum LoreLineWell: Hashable, Sendable {
    case added, removed
}

/// How the editor draws: the page's text size, spell check, Markdown on the caret line, the reading column and the
/// room the caller's top bar and dock take.
public struct LoreEditorSettings: Equatable, Sendable {
    /// Body size: Small 13, Medium 15, Large 17; headings scale from it.
    public var fontSize: CGFloat
    public var spellCheck: Bool
    /// Off: Markdown stays hidden on the caret line too.
    public var markersOnActiveLine: Bool
    /// The reading column, centred; narrower windows keep `Space.s6` each side.
    public var column: CGFloat
    /// Room under the top bar and above the dock: the text scrolls under them.
    public var topInset: CGFloat
    public var bottomInset: CGFloat
    /// Read-only (History's diff): no caret, no Markdown, no checkbox clicks; links still open.
    public var editable: Bool
    /// Zero-based line indexes drawn on a green (added) or red (removed, struck through) well.
    public var lineWells: [Int: LoreLineWell]

    public init(
        fontSize: CGFloat = 15, spellCheck: Bool = false, markersOnActiveLine: Bool = true, column: CGFloat = 680,
        topInset: CGFloat = 0, bottomInset: CGFloat = 0, editable: Bool = true, lineWells: [Int: LoreLineWell] = [:]
    ) {
        self.fontSize = fontSize
        self.spellCheck = spellCheck
        self.markersOnActiveLine = markersOnActiveLine
        self.column = column
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.editable = editable
        self.lineWells = lineWells
    }
}

/// A note the `[[` picker offers.
public struct LoreLinkCandidate: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let folder: String?

    public init(id: String, title: String, folder: String?) {
        self.id = id
        self.title = title
        self.folder = folder
    }
}

/// How the editor reaches the other notes: the picker's candidates (the editor matches and ranks them), whether a
/// title is a note, opening one, and creating one (from the picker or a missing link).
public struct LoreEditorLinks {
    public var candidates: @MainActor (String) -> [LoreLinkCandidate]
    public var exists: @MainActor (String) -> Bool
    public var open: @MainActor (String) -> Void
    public var create: @MainActor (String) -> Void
    /// The folder a created note goes in, for the missing-link popover's words ("Create it in Harbor…").
    public var folder: String?
    /// Changes when the notes a link can reach change (one was made, renamed, trashed): the page redraws its links.
    public var revision: Int = 0

    public init(
        candidates: @escaping @MainActor (String) -> [LoreLinkCandidate], exists: @escaping @MainActor (String) -> Bool,
        open: @escaping @MainActor (String) -> Void, create: @escaping @MainActor (String) -> Void,
        folder: String? = nil
    ) {
        self.candidates = candidates
        self.exists = exists
        self.open = open
        self.create = create
        self.folder = folder
    }

    /// No links: every `[[…]]` reads as a note and nothing opens.
    public static var none: LoreEditorLinks {
        LoreEditorLinks(candidates: { _ in [] }, exists: { _ in true }, open: { _ in }, create: { _ in })
    }
}

/// Lore's live-preview Markdown editor: one note in a centred reading column, Markdown shown only on the caret line,
/// no scroll bar. The link picker and the missing-link popover draw over it.
public struct LoreEditor: View {
    @Binding var text: String
    let controller: LoreEditorController
    let settings: LoreEditorSettings
    let links: LoreEditorLinks
    @Environment(\.corePalette) private var palette

    public init(
        text: Binding<String>, controller: LoreEditorController, settings: LoreEditorSettings = .init(),
        links: LoreEditorLinks = .none
    ) {
        self._text = text
        self.controller = controller
        self.settings = settings
        self.links = links
    }

    public var body: some View {
        EditorRepresentable(
            text: $text, controller: controller, settings: settings, links: links, accent: palette.accent
        )
        .overlay(alignment: .topLeading) { EditorPopovers(controller: controller, links: links) }
    }
}

/// The text view in its scroll view (no scroll bar).
struct EditorRepresentable: NSViewRepresentable {
    @Binding var text: String
    let controller: LoreEditorController
    let settings: LoreEditorSettings
    let links: LoreEditorLinks
    let accent: CoreAccent

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.verticalScrollElasticity = .allowed
        let tv = EditorTextView()
        tv.string = text
        scroll.documentView = tv
        update(tv)
        controller.attach(tv)
        tv.restyle()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? EditorTextView else { return }
        // A keystroke comes back here as the same text: it was already parsed and styled once in the text view.
        let restyle = update(tv)
        if tv.string != text {
            // The note changed from outside (another note, a merge, a restore): keep the caret where it can be.
            let selection = tv.selectedRange()
            tv.string = text
            let length = (text as NSString).length
            tv.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
            tv.forgetUndo()
            tv.restyle()
            controller.selectionChanged(in: tv)
        } else if restyle {
            tv.restyle()
        }
    }

    /// Hands the view its settings; true when they change how it looks.
    @discardableResult private func update(_ tv: EditorTextView) -> Bool {
        let changed = tv.settings != settings
        let relinked = tv.links.revision != links.revision
        tv.settings = settings
        tv.links = links
        tv.controller = controller
        controller.links = links
        let style = EditorStyle(body: settings.fontSize, accent: NSColor(accent.fill))
        let restyle = changed || relinked || tv.style != style
        tv.style = style
        tv.isEditable = settings.editable
        tv.isSelectable = true
        tv.isContinuousSpellCheckingEnabled = settings.spellCheck && settings.editable
        let binding = $text
        tv.onText = { new in if binding.wrappedValue != new { binding.wrappedValue = new } }
        if changed { tv.applyGeometry() }
        return restyle
    }
}
