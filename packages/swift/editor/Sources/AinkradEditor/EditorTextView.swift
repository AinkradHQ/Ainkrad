import AinkradUI
import AppKit

/// The Outline's jump: a heading's line on a well that settles from selection to a quiet well (1.2 s, once).
struct JumpFlash {
    let range: NSRange
    let start: Date
}

/// The note's text view: TextKit 1 (its layout is what the drawing measures), restyled after every edit and every
/// caret move between lines, with the clicks (checkboxes, links, placeholders), the pointer over links, and the keys
/// (tools, list Return and Tab, the link picker's arrows).
@MainActor
final class EditorTextView: NSTextView {
    var style: EditorStyle?
    var settings = LoreEditorSettings()
    var links = LoreEditorLinks.none
    weak var controller: LoreEditorController?
    /// The binding's setter.
    var onText: ((String) -> Void)?
    let images = ImageCache()

    private(set) var lines: [MarkdownLine] = []
    /// The text `lines` were parsed from.
    private var parsed = ""
    /// A restyle is queued for right after the storage's edit.
    private var restylePending = false

    /// The lines of the text now, parsed once per change.
    var currentLines: [MarkdownLine] {
        if parsed != string {
            lines = MarkdownLines.parse(string)
            parsed = string
        }
        return lines
    }
    var decorations: [Decoration] = []
    var lineWellDecorations: [(range: NSRange, kind: LoreLineWell, indent: CGFloat)] = []
    var jumpFlash: JumpFlash?
    private var reveal: Set<Int> = []
    private var hover: NSRange?
    private var flashTimer: Task<Void, Never>?
    private var tracking: NSTrackingArea?

    convenience init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 680, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        drawsBackground = false
        isRichText = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        images.onLoad = { [weak self] in self?.restyle() }
    }

    // MARK: Geometry

    /// The reading column, centred; narrower windows keep `Space.s6` each side. The top and bottom insets give the
    /// caller's top bar and dock their room while the text scrolls under them.
    func applyGeometry() {
        let side = max(Space.s6, ((bounds.width - settings.column) / 2).rounded())
        let inset = NSSize(width: side, height: (settings.topInset + settings.bottomInset) / 2)
        if textContainerInset != inset {
            textContainerInset = inset
            restyle()
        }
    }

    override var textContainerOrigin: NSPoint { NSPoint(x: textContainerInset.width, y: settings.topInset) }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged {
            applyGeometry()
            restyle()
        }
    }

    // MARK: Styling

    /// This note's own Undo: another note's edits are never undone here (each note gets a new text view).
    private let ownUndo = UndoManager()
    override var undoManager: UndoManager? { ownUndo }

    /// Forgets Undo, for a text set from outside (a merge, a restore).
    func forgetUndo() { ownUndo.removeAllActions() }

    /// Parses (once) and restyles the whole note, then redraws.
    func restyle() {
        _ = currentLines
        guard style != nil else { return }
        reveal = revealedLines()
        styleParsed()
    }

    /// Restyles from the lines already parsed.
    func styleParsed() {
        guard let style, let storage = textStorage else { return }
        // Never restyle inside the storage's own edit (AppKit fixes the selection while it tells the layout manager of
        // a change, and the selection lands here): attributes changed then leave the layout manager's ranges behind the
        // text, and a draw later reads past its end. Restyle right after instead.
        guard storage.editedMask.isEmpty else { return restyleAfterEdit() }
        // The lines always come from the text as it is now, never from the text before a change.
        let lines = currentLines
        restylePending = false
        reveal = reveal.filter { $0 < lines.count }
        var input = StyleInput()
        input.reveal = reveal
        input.hover = hover
        let links = self.links
        input.exists = { links.exists($0) }
        input.width = max(0, bounds.width - textContainerInset.width * 2)
        input.imageAspect = { [images] in images.aspect(for: $0) }
        input.imageFailed = { [images] in images.failed(url: $0) }
        decorations = MarkdownStyler.style(storage, lines: lines, input: input, style: style)
        for case .image(_, let url, _, _) in decorations where !images.failed(url: url) { images.load(url) }
        applyLineWells(style)
        typingAttributes = [.font: style.bodyFont, .foregroundColor: style.ink]
        needsDisplay = true
    }

    private func applyLineWells(_ s: EditorStyle) {
        lineWellDecorations = []
        guard let storage = textStorage, !settings.lineWells.isEmpty else { return }
        storage.beginEditing()
        defer { storage.endEditing() }
        for (index, kind) in settings.lineWells where index < lines.count {
            let line = lines[index]
            let indent: CGFloat = line.isList ? -Space.s1 : -Space.s2h
            lineWellDecorations.append((line.range, kind, indent))
            guard kind == .removed, line.range.length > 0 else { continue }
            let body = NSIntersectionRange(
                NSRange(
                    location: line.range.location + line.markerLength, length: line.range.length - line.markerLength),
                NSRange(location: 0, length: storage.length))
            guard body.length > 0 else { continue }
            storage.addAttributes(
                [
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: s.red,
                    .foregroundColor: s.ink2,
                ],
                range: body)
        }
    }

    /// The lines the selection touches show their Markdown (none when read-only or turned off in Settings).
    private func revealedLines() -> Set<Int> {
        guard isEditable, settings.markersOnActiveLine, window?.firstResponder === self else { return [] }
        let selection = selectedRange()
        let end = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        var out: Set<Int> = []
        for (i, line) in currentLines.enumerated()
        where line.range.location <= end && NSMaxRange(line.range) >= selection.location {
            out.insert(i)
        }
        return out
    }

    /// Restyles once the edit in progress has been processed (coalesced).
    private func restyleAfterEdit() {
        guard !restylePending else { return }
        restylePending = true
        DispatchQueue.main.async { [weak self] in
            // A restyle since (the change's own, in `didChangeText`) already covered it.
            guard let self, restylePending else { return }
            restyle()
        }
    }

    func selectionMoved() {
        // Mid-edit, the lines describe the old text: the restyle after the edit reveals the right ones.
        if let storage = textStorage, !storage.editedMask.isEmpty {
            restyleAfterEdit()
            return
        }
        let now = revealedLines()
        if now != reveal {
            reveal = now
            styleParsed()
        }
        if jumpFlash != nil, flashTimer == nil {
            jumpFlash = nil
            needsDisplay = true
        }
        controller?.selectionChanged(in: self)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard !stillSelecting, style != nil else { return }
        selectionMoved()
    }

    /// One parse and one restyle per change; the controller reads the same lines.
    override func didChangeText() {
        super.didChangeText()
        restyle()
        onText?(string)
        controller?.selectionChanged(in: self)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        selectionMoved()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.selectionMoved() }
        return ok
    }

    /// One edit through the text view, so Undo has it.
    func perform(_ edit: LoreEdit) {
        guard isEditable, shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()
        setSelectedRange(edit.selection)
    }

    // MARK: Jump

    func jump(toHeading offset: Int) {
        guard let line = lines.first(where: { LoreEdits.contains($0, offset) }),
            let box = box(of: line.range), let clip = enclosingScrollView?.contentView
        else { return }
        let y = max(0, min(box.minY - settings.topInset - Space.s4, frame.height - clip.bounds.height))
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduce {
            clip.setBoundsOrigin(NSPoint(x: 0, y: y))
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.ui
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
                clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
            }
        }
        enclosingScrollView?.reflectScrolledClipView(clip)
        jumpFlash = JumpFlash(range: line.range, start: .now)
        flashTimer?.cancel()
        // Redraws while the flash settles (1.2 s), then stops: nothing loops.
        flashTimer = Task { [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, !Task.isCancelled else { return }
                self.needsDisplay = true
            }
            self?.flashTimer = nil
        }
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let link = linkRange(at: point)
        if link != hover {
            hover = link
            styleParsed()
        }
        if link != nil || (isEditable && checkbox(at: point) != nil) {
            NSCursor.pointingHand.set()
        } else {
            super.mouseMoved(with: event)
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if hover != nil {
            hover = nil
            styleParsed()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isEditable, let line = checkbox(at: point) {
            if let edit = LoreEdits.toggleTask(text: string, at: line.location, selection: selectedRange()) {
                perform(edit)
            }
            return
        }
        if let index = characterIndex(at: point) {
            let caretLine = reveal.contains { lines.indices.contains($0) && LoreEdits.contains(lines[$0], index) }
            if let target = textStorage?.attribute(.loreLink, at: index, effectiveRange: nil) as? String,
                !caretLine || event.modifierFlags.contains(.command)
            {
                if links.exists(target) {
                    links.open(target)
                } else {
                    controller?.showMissing(target, at: linkRect(at: index), in: self)
                }
                return
            }
            var placeholder = NSRange()
            if isEditable, textStorage?.attribute(.lorePlaceholder, at: index, effectiveRange: &placeholder) != nil {
                window?.makeFirstResponder(self)
                setSelectedRange(placeholder)
                return
            }
        }
        super.mouseDown(with: event)
    }

    /// The character under a point, when the point is on its glyph (not past a line's end).
    func characterIndex(at point: NSPoint) -> Int? {
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: local, in: textContainer)
        let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard rect.insetBy(dx: -1, dy: 0).contains(local) else { return nil }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        return index < storage.length ? index : nil
    }

    private func linkRange(at point: NSPoint) -> NSRange? {
        guard let index = characterIndex(at: point) else { return nil }
        var range = NSRange()
        guard textStorage?.attribute(.loreLink, at: index, effectiveRange: &range) != nil else { return nil }
        return range
    }

    private func linkRect(at index: Int) -> NSRect {
        var range = NSRange()
        _ = textStorage?.attribute(.loreLink, at: index, effectiveRange: &range)
        return glyphRects(of: range).reduce(NSRect.null) { $0.union($1) }
    }

    /// The checkbox under a point: its line's range.
    private func checkbox(at point: NSPoint) -> NSRange? {
        guard let style else { return nil }
        for case .checkbox(let range, _, let indent) in decorations {
            guard let line = firstLine(of: range) else { continue }
            let side = style.checkbox
            let frame = NSRect(x: columnX + indent, y: line.midY - side / 2, width: side, height: side)
            if frame.insetBy(dx: -4, dy: -4).contains(point) { return range }
        }
        return nil
    }

    // MARK: Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let tool = Self.tool(for: event) else {
            return super.performKeyEquivalent(with: event)
        }
        controller?.apply(tool)
        return true
    }

    /// ⌘B, ⌘1–⌘3, ⇧⌘7, ⇧⌘9, ⌥⌘C (by key position, as the Format menu's shortcuts are).
    static func tool(for event: NSEvent) -> LoreTool? {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (mods, event.keyCode) {
        case ([.command], 11): return .bold
        case ([.command], 18): return .heading(1)
        case ([.command], 19): return .heading(2)
        case ([.command], 20): return .heading(3)
        case ([.command, .shift], 26): return .list
        case ([.command, .shift], 25): return .checklist
        case ([.command, .option], 8): return .codeBlock
        default: return nil
        }
    }

    override func keyDown(with event: NSEvent) {
        // ⌘↩ in the picker: Create "…".
        if controller?.isPicking == true, event.keyCode == 36, event.modifierFlags.contains(.command) {
            controller?.pickCreate()
            return
        }
        super.keyDown(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        if controller?.isPicking == true { return controller?.pickSelected() ?? () }
        if let edit = LoreEdits.newline(text: string, selection: selectedRange()) { return perform(edit) }
        super.insertNewline(sender)
    }

    override func insertTab(_ sender: Any?) {
        if let edit = LoreEdits.indent(text: string, selection: selectedRange(), outdent: false) {
            return perform(edit)
        }
        // A selection across plain lines keeps its text: Tab only indents list items.
        if selectedRange().length > 0 { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if let edit = LoreEdits.indent(text: string, selection: selectedRange(), outdent: true) { return perform(edit) }
        super.insertBacktab(sender)
    }

    override func moveUp(_ sender: Any?) {
        if controller?.isPicking == true { return controller?.movePicker(-1) ?? () }
        super.moveUp(sender)
    }

    override func moveDown(_ sender: Any?) {
        if controller?.isPicking == true { return controller?.movePicker(1) ?? () }
        super.moveDown(sender)
    }

    override func cancelOperation(_ sender: Any?) {
        if controller?.dismissPopovers() == true { return }
        super.cancelOperation(sender)
    }
}
