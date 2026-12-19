import AppKit
import Observation

/// Drives one editor from outside: the dock's tools and their lit state, the Outline's jump, focus, and the link
/// picker and missing-link popover the editor shows over itself.
@MainActor @Observable
public final class LoreEditorController {
    /// What the caret is in: the dock lights these.
    public private(set) var activeTools: Set<LoreTool> = []

    /// The `[[` picker: where the `[[` starts, what follows it, the rows and the lit one, and where to draw it (the
    /// editor's coordinates, top-left origin).
    struct Picker: Equatable {
        var start: Int
        var query: String
        var rows: [PickerRow]
        var selected: Int
        var anchor: CGRect
        /// The lit row is "Create …" (one past the notes).
        var createSelected: Bool { selected == rows.count }
    }
    struct PickerRow: Equatable, Identifiable {
        let candidate: LoreLinkCandidate
        /// The matched characters, as offsets into `label`.
        let matched: [Int]
        /// What the row shows: the title, or "Title · Folder" when only that matched.
        var label: String? = nil
        var id: String { candidate.id }
        var text: String { label ?? candidate.title }
    }
    /// A click on a link to a note that doesn't exist yet.
    struct Missing: Equatable {
        let title: String
        let anchor: CGRect
    }

    /// What the views draw. The controller itself reads only the shadows below, never these: it runs from the text
    /// view's callbacks, which can land while SwiftUI is tracking a view's reads.
    private(set) var picker: Picker?
    private(set) var missing: Missing?
    @ObservationIgnored private var pickerNow: Picker? {
        didSet { if picker != pickerNow { picker = pickerNow } }
    }
    @ObservationIgnored private var missingNow: Missing? {
        didSet { if missing != missingNow { missing = missingNow } }
    }
    @ObservationIgnored private var toolsNow: Set<LoreTool> = []

    /// The `[[` picker is open (for the text view's keys, which mustn't read the observed state).
    var isPicking: Bool { pickerNow != nil }

    @ObservationIgnored weak var textView: EditorTextView?
    @ObservationIgnored var links = LoreEditorLinks.none
    /// Esc closed the picker for the `[[` starting here: it stays shut until another `[[`.
    @ObservationIgnored private var dismissedAt: Int?
    /// A jump asked for before the text view was there.
    @ObservationIgnored private var pendingJump: Int?

    public init() {}

    // MARK: Public

    public func apply(_ tool: LoreTool) {
        guard let tv = textView, let edit = LoreEdits.apply(tool, text: tv.string, selection: tv.selectedRange())
        else { return }
        tv.window?.makeFirstResponder(tv)
        // A tool's change is one Undo step of its own, never merged into the typing around it.
        tv.breakUndoCoalescing()
        tv.perform(edit)
        tv.breakUndoCoalescing()
        if tool == .link { dismissedAt = nil }
        selectionChanged(in: tv)
    }

    public func jump(toHeading offset: Int) {
        guard let tv = textView else {
            pendingJump = offset
            return
        }
        tv.jump(toHeading: offset)
    }

    /// Rename: the title's words selected (the first `# ` line, without its marker), to type over.
    public func selectTitle() {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(LoreMarkdown.titleRange(tv.string) ?? NSRange(location: 0, length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
    }

    public func focus() {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
    }

    public func insert(_ text: String) {
        guard let tv = textView else { return }
        tv.perform(
            LoreEdit(
                range: tv.selectedRange(), replacement: text,
                selection: NSRange(location: tv.selectedRange().location + text.utf16.count, length: 0)))
    }

    // MARK: From the text view

    func attach(_ tv: EditorTextView) {
        textView = tv
        dismissedAt = nil
        // A new note's caret: the dock shows what it is in, not the last note's tools.
        DispatchQueue.main.async { [weak self, weak tv] in if let tv { self?.selectionChanged(in: tv) } }
        if let offset = pendingJump {
            pendingJump = nil
            DispatchQueue.main.async { tv.jump(toHeading: offset) }
        }
    }

    func selectionChanged(in tv: EditorTextView) {
        let tools = LoreEdits.activeTools(text: tv.string, selection: tv.selectedRange(), lines: tv.currentLines)
        if tools != toolsNow {
            toolsNow = tools
            activeTools = tools
        }
        refreshPicker(tv)
        if missingNow != nil, tv.window?.firstResponder === tv { missingNow = nil }
    }

    private func refreshPicker(_ tv: EditorTextView) {
        let selection = tv.selectedRange()
        guard tv.isEditable, selection.length == 0,
            let trigger = LoreEdits.linkTrigger(text: tv.string, caret: selection.location, lines: tv.currentLines),
            trigger.start != dismissedAt
        else {
            // The `[[` that Esc closed is gone (deleted, or the caret left it): the next one opens the picker again.
            if LoreEdits.linkTrigger(text: tv.string, caret: selection.location, lines: tv.currentLines) == nil {
                dismissedAt = nil
            }
            if pickerNow != nil { pickerNow = nil }
            return
        }
        let rows = Self.rank(links.candidates(trigger.query), query: trigger.query)
        let anchor = tv.anchor(forCharacter: trigger.start)
        let selected = pickerNow.map { min($0.selected, rows.count) } ?? 0
        pickerNow = Picker(
            start: trigger.start, query: trigger.query, rows: rows, selected: rows.isEmpty ? 0 : selected,
            anchor: anchor)
    }

    func movePicker(_ delta: Int) {
        guard var p = pickerNow else { return }
        p.selected = (p.selected + delta + p.rows.count + 1) % (p.rows.count + 1)
        pickerNow = p
    }

    func pickSelected() {
        guard let p = pickerNow else { return }
        if p.createSelected { return pickCreate() }
        link(p.rows[p.selected].candidate.title)
    }

    func pick(_ row: PickerRow) { link(row.candidate.title) }

    /// "Create …": the link, and the note behind it.
    func pickCreate() {
        guard let p = pickerNow, !p.query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let title = p.query.trimmingCharacters(in: .whitespaces)
        link(title)
        links.create(title)
    }

    private func link(_ title: String) {
        guard let tv = textView,
            let edit = LoreEdits.completeLink(text: tv.string, caret: tv.selectedRange().location, title: title)
        else { return }
        pickerNow = nil
        tv.perform(edit)
    }

    func showMissing(_ title: String, at rect: NSRect, in tv: EditorTextView) {
        missingNow = Missing(title: title, anchor: tv.anchor(for: rect))
    }

    func createMissing() {
        guard let m = missingNow else { return }
        missingNow = nil
        links.create(m.title)
    }

    func closeMissing() { missingNow = nil }

    /// Esc: the picker (keep typing) or the popover. False when neither was open.
    func dismissPopovers() -> Bool {
        if let p = pickerNow {
            dismissedAt = p.start
            pickerNow = nil
            return true
        }
        if missingNow != nil {
            missingNow = nil
            return true
        }
        return false
    }

    // MARK: Matching

    /// The candidates that match `query`, best first, with the letters that matched: a run at the start, then at a
    /// word's start, then anywhere, then letters in order; shorter titles first among equals.
    static func rank(_ candidates: [LoreLinkCandidate], query: String, limit: Int = 6) -> [PickerRow] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var scored: [(Int, PickerRow)] = []
        for candidate in candidates {
            if let (score, matched) = match(q, candidate.title.lowercased()) {
                scored.append((score, PickerRow(candidate: candidate, matched: matched)))
            } else if let folder = candidate.folder {
                // Matched with its folder: shown as "Title · Folder", as the mockup's picker does.
                let shown = "\(candidate.title) · \(folder)"
                guard let (score, matched) = match(q, shown.lowercased()) else { continue }
                let named = LoreLinkCandidate(id: candidate.id, title: candidate.title, folder: candidate.folder)
                scored.append((score + 4, PickerRow(candidate: named, matched: matched, label: shown)))
            }
        }
        return scored.sorted {
            $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.candidate.title.count < $1.1.candidate.title.count
        }.prefix(limit).map(\.1)
    }

    static func match(_ query: String, _ title: String) -> (Int, [Int])? {
        guard !query.isEmpty else { return (0, []) }
        let chars = Array(title)
        if let r = title.range(of: query) {
            let start = title.distance(from: title.startIndex, to: r.lowerBound)
            let wordStart = start == 0 || !chars[start - 1].isLetter
            return (start == 0 ? 0 : wordStart ? 1 : 2, Array(start..<start + query.count))
        }
        var matched: [Int] = []
        var i = 0
        for q in query {
            while i < chars.count, chars[i] != q { i += 1 }
            guard i < chars.count else { return nil }
            matched.append(i)
            i += 1
        }
        return (3, matched)
    }
}

extension EditorTextView {
    /// A rect in the text view as the editor's SwiftUI coordinates (top-left origin of the scroll view).
    func anchor(for rect: NSRect) -> CGRect {
        guard let scroll = enclosingScrollView else { return rect }
        let r = scroll.convert(rect, from: self)
        return scroll.isFlipped
            ? r : CGRect(x: r.minX, y: scroll.bounds.height - r.maxY, width: r.width, height: r.height)
    }

    func anchor(forCharacter index: Int) -> CGRect {
        let rects = glyphRects(
            of: NSRange(location: index, length: min(2, max(0, (string as NSString).length - index))))
        return anchor(for: rects.first ?? NSRect(x: columnX, y: 0, width: 1, height: 20))
    }
}
