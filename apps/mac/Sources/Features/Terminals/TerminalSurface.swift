import AinkradUI
import AppKit
import SwiftTerm
import SwiftUI

/// The SwiftTerm view for one terminal, and the only place that touches it. The emulator draws into AppKit views while
/// it parses, so output is fed on the main actor (SwiftTerm's note that `feed` may run elsewhere doesn't hold: it
/// crashed on a cursor view in the old app).
@MainActor
final class TerminalSurface: NSObject, TerminalEngine, TerminalViewDelegate {
    let container = SurfaceContainer()
    var view: NSView { container }
    private let term: TerminalView
    private var style: TerminalStyle?
    /// Bytes for the shell (a dropped or pasted file arrives as its escaped path); `typed` false for the emulator's
    /// answers to live output.
    var onInput: ((Data, Bool) -> Void)?
    /// The screen now fits this many columns and rows (only while it fills its well).
    var onFit: ((_ cols: Int, _ rows: Int) -> Void)?
    var onBell: (() -> Void)?
    var onEnd: (() -> Void)?
    /// Watches for ⌘⌫ while this terminal is the first responder (SwiftTerm's key handling can't be overridden).
    private var endKeys: Any?

    /// True while history is drawn: the emulator's answers to old questions in it (a device-attributes query sent long
    /// ago) are dropped, or they would land in the shell as typed text ("0u65;4;1;2;6;…c").
    private(set) var replaying = false
    /// True while any output is drawn: whatever the emulator sends meanwhile is its answer, not typing.
    private var feeding = false

    override init() {
        term = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        super.init()
        term.terminalDelegate = self
        term.optionAsMetaKey = true
        // OSC 52 (a program copies to the clipboard): SwiftTerm's Mac view never passes it on, so it's handled here,
        // and only from live output (each reattach replays history).
        term.getTerminal().registerOscHandler(code: 52) { [weak self] data in
            MainActor.assumeIsolated { self?.copy(osc52: data) }
        }
        container.addSubview(term)
        container.term = term
        container.surface = self
        endKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.endKey(event) ?? false } ? nil : event
        }
        container.wantsLayer = true
        container.layer?.cornerRadius = Radius.cardMac
        container.layer?.masksToBounds = true
    }

    /// Theme, font and cursor from Settings → Terminals; every open terminal follows a change at once.
    func apply(_ style: TerminalStyle) {
        guard style != self.style else { return }
        self.style = style
        let colors = style.colors
        term.font = style.font.font(CGFloat(style.size))
        term.nativeBackgroundColor = TerminalColors.ns(colors.background)
        // See-through: the text over `TerminalFill`, which SwiftUI draws behind the well.
        term.drawsDefaultBackground = style.solid
        term.nativeForegroundColor = TerminalColors.ns(colors.text)
        term.caretColor = TerminalColors.ns(colors.cursor)
        term.installColors(
            colors.ansi.map {
                SwiftTerm.Color(
                    red: UInt16($0 >> 16 & 0xFF) * 257, green: UInt16($0 >> 8 & 0xFF) * 257,
                    blue: UInt16($0 & 0xFF) * 257)
            })
        let shape: CursorStyle =
            switch (style.cursor, style.blink) {
            case (.block, true): .blinkBlock
            case (.block, false): .steadyBlock
            case (.bar, true): .blinkBar
            case (.bar, false): .steadyBar
            case (.underline, true): .blinkUnderline
            case (.underline, false): .steadyUnderline
            }
        term.getTerminal().setCursorStyle(shape)
        container.colors = colors
        container.solid = style.solid
        container.needsLayout = true
    }

    /// ⌘⌫ with this terminal as the first responder: End…; anything else goes on as it was.
    private func endKey(_ event: NSEvent) -> Bool {
        guard KeyCombo(event: event) == TerminalKey.end.combo, event.window?.firstResponder === term, let onEnd
        else { return false }
        onEnd()
        return true
    }

    /// Stops watching the keys; the screen is going away.
    func stop() {
        if let endKeys { NSEvent.removeMonitor(endKeys) }
        endKeys = nil
    }

    // MARK: Output

    /// Draws `data`. `history` is output written before this attach: drawn without answering what it asks.
    func feed(_ data: Data, history: Bool) {
        replaying = history
        feeding = true
        defer {
            replaying = false
            feeding = false
        }
        term.feed(byteArray: [UInt8](data)[...])
    }

    /// Clears the screen and scrollback (a ring replay follows).
    func reset() { feed(Data("\u{1b}c".utf8), history: true) }

    /// The most text an assistive tool reads, and the most it types, in bytes.
    nonisolated static let textMost = 4096

    /// The last of the screen and scrollback as text: for VoiceOver.
    func visibleText(limit: Int = textMost) -> String {
        String(decoding: term.getTerminal().getBufferAsData().suffix(limit), as: UTF8.self)
    }

    // MARK: Size

    var hasRealFrame: Bool {
        container.window != nil && !container.isHiddenOrHasHiddenAncestor
            && container.bounds.width >= TerminalMetrics.realWidth
            && container.bounds.height >= TerminalMetrics.realHeight
    }
    var size: (cols: Int, rows: Int) { (term.getTerminal().cols, term.getTerminal().rows) }

    /// Fill the well (this screen sizes the terminal), or show it at another device's size inside it.
    func layoutMode(_ mode: TerminalLayoutMode) {
        if case .letterbox(let cols, let rows) = mode, size != (cols, rows) { term.resize(cols: cols, rows: rows) }
        container.mode = mode
        container.needsLayout = true
    }

    func layoutNow() { container.layoutSubtreeIfNeeded() }

    /// The columns and rows a well of this size fits in this style, as a screen of its own would lay it out.
    static func grid(well: CGSize, style: TerminalStyle) -> (cols: Int, rows: Int) {
        let probe = TerminalSurface()
        defer { probe.stop() }
        probe.apply(style)
        // SwiftTerm puts a new frame's grid off by a moment, and `size` is read at once.
        probe.term.applyResizeImmediately = true
        probe.container.frame = CGRect(origin: .zero, size: well)
        probe.layoutNow()
        return probe.size
    }

    /// Text set by dictation or another assistive tool is typed at the prompt as plain text (2027-01-01 walk: it was
    /// dropped). Nothing it sets presses Return or sends a control key: the person does.
    func type(_ text: String) {
        let plain = Self.plain(text)
        guard plain.contains(where: { !$0.isWhitespace }) else { return }
        term.insertText(plain, replacementRange: NSRange(location: 0, length: 0))
    }

    /// `text` with newlines and tabs as spaces, no other control character, and at most `textMost` bytes. Its own
    /// spaces stay: " status" dictated after "git" must not read "gitstatus".
    nonisolated static func plain(_ text: String) -> String {
        var plain = ""
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                plain.unicodeScalars.append(" ")
            } else if scalar.properties.generalCategory != .control {
                plain.unicodeScalars.append(scalar)
            }
        }
        while plain.utf8.count > textMost { plain.unicodeScalars.removeLast() }
        return plain
    }

    func focus() { container.window?.makeFirstResponder(term) }

    var fullScreenProgram: Bool { term.getTerminal().isCurrentBufferAlternate }

    #if DEBUG
    /// What the emulator holds and where its view is (the debug `termstat:` probe).
    var probe: [String: Any] {
        let t = term.getTerminal()
        let text = visibleText(limit: 2000).trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            "termView": "\(ObjectIdentifier(term).hashValue)", "termFrame": NSStringFromRect(term.frame),
            "termWindow": term.window?.windowNumber ?? -1, "termHidden": term.isHiddenOrHasHiddenAncestor,
            "cols": t.cols, "rows": t.rows, "cursor": [t.getCursorLocation().x, t.getCursorLocation().y],
            // Never the screen's text: only how much there is.
            "textLength": text.count, "mode": "\(container.mode)",
            "fullScreenProgram": fullScreenProgram, "replaying": replaying,
        ]
    }
    #endif

    // MARK: TerminalViewDelegate (called on the main thread)

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { if container.mode == .fill { onFit?(newCols, newRows) } }
    }
    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Data(data)
        MainActor.assumeIsolated { if !replaying { onInput?(bytes, !feeding) } }
    }
    nonisolated func scrolled(source: TerminalView, position: Double) {
        MainActor.assumeIsolated { container.showThumb() }
    }
    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        MainActor.assumeIsolated { _ = NSWorkspace.shared.open(url) }
    }
    nonisolated func bell(source: TerminalView) {
        MainActor.assumeIsolated { if !replaying { onBell?() } }
    }
    /// OSC 52 as `c;<base64>`: the program copies to the clipboard, without asking (a design choice, as most
    /// terminals do); never from replayed history, and never more than `osc52Most` of text.
    private func copy(osc52 data: ArraySlice<UInt8>) {
        guard !replaying, data.count >= 2, data.count <= TerminalMetrics.osc52Most * 4 / 3 + 4,
            data[data.startIndex] == UInt8(ascii: "c"),
            data[data.startIndex + 1] == UInt8(ascii: ";"),
            let content = Data(base64Encoded: Data(data.dropFirst(2)))
        else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(decoding: content, as: UTF8.self), forType: .string)
    }

    nonisolated func clipboardCopy(source: TerminalView, content: Data) {}
    nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// Lays the terminal out in its well: filling it with an even margin, or at another device's size in the corner
/// ("Sized by another device"), on a darker, striped well. Flipped, so the top-left is the origin.
final class SurfaceContainer: NSView {
    var mode = TerminalLayoutMode.fill
    var colors: TerminalColors?
    /// The terminal's background is solid: the well paints it. See-through, the well stays clear over `TerminalFill`.
    var solid = true
    weak var term: TerminalView?
    weak var surface: TerminalSurface?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    /// The terminal's own grey scroller is hidden and its strip pushed past the right edge, so the screen has the same
    /// margin on every side; a thin thumb stands in for it while the output scrolls.
    private let thumb = CALayer()
    /// The thumb's least share of the height.
    private static let thumbLeast = 0.05
    private var fade: DispatchWorkItem?
    /// The screen as an assistive tool last read it, which is never typed back; and that text or the value written
    /// since, which a write is typed without. All tools share them: one's read can drop another's write (accepted).
    private var lastRead = ""
    private var lastValue = ""
    /// The mockup's well: 12 pt above and below, 16 at the sides.
    private let inset = NSEdgeInsets(top: Space.s3, left: Space.s4, bottom: Space.s3, right: Space.s4)

    override func layout() {
        super.layout()
        guard let term, let colors else { return }
        let strip = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        for case let scroller as NSScroller in term.subviews { scroller.isHidden = true }
        let background = TerminalColors.ns(colors.background)
        switch mode {
        case .fill:
            layer?.backgroundColor = solid ? background.cgColor : NSColor.clear.cgColor
            term.frame = CGRect(
                x: inset.left, y: inset.top, width: bounds.width - inset.left - inset.right + strip,
                height: bounds.height - inset.top - inset.bottom)
            term.layer?.cornerRadius = 0
        case .letterbox:
            layer?.backgroundColor = Self.stripes(on: background).cgColor
            // SwiftTerm pads the left as wide as the scroller, which its optimal size leaves out: add it (and a little
            // slack under a cell for rounding), or the emulator fits two columns fewer than the size.
            let want = term.getOptimalFrameSize().size
            term.frame = CGRect(
                x: Space.s2, y: Space.s2, width: min(want.width, bounds.width - Space.s4) + strip + Space.half,
                height: min(want.height, bounds.height - Space.s4))
            term.wantsLayer = true
            term.layer?.cornerRadius = Radius.control
            term.layer?.masksToBounds = true
        }
        placeThumb()
    }

    /// The letterbox's well: the background a step darker, with faint diagonal stripes (the mockup's `.ov-letterbox`).
    private static func stripes(on background: NSColor) -> NSColor {
        let dark = background.blended(withFraction: TerminalMetrics.letterboxDarken, of: .black) ?? background
        let light = background.brightnessComponent > 0.5  // a light theme (Paper)
        let image = NSImage(size: NSSize(width: Space.s3, height: Space.s3), flipped: false) { rect in
            dark.setFill()
            rect.fill()
            let line = NSBezierPath()
            line.move(to: NSPoint(x: 0, y: 0))
            line.line(to: NSPoint(x: rect.width, y: rect.height))
            line.lineWidth = Space.s1h
            (light
                ? NSColor.black.withAlphaComponent(TerminalMetrics.stripeOnLight)
                : NSColor.white.withAlphaComponent(TerminalMetrics.stripeOnDark)).setStroke()
            line.stroke()
            return true
        }
        return NSColor(patternImage: image)
    }

    private func placeThumb() {
        guard let term, let layer else { return }
        if thumb.superlayer == nil {
            thumb.cornerRadius = Space.half
            thumb.opacity = 0
            layer.addSublayer(thumb)
        }
        // The theme's dim ink, so it reads on Paper as on the dark themes.
        thumb.backgroundColor = colors.map { TerminalColors.ns($0.dim).cgColor }
        let height = max(Space.s6, bounds.height * max(Self.thumbLeast, min(1, term.scrollThumbsize)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumb.frame = CGRect(
            x: bounds.width - Space.s2, y: (bounds.height - height) * CGFloat(term.scrollPosition), width: Space.s1,
            height: height)
        CATransaction.commit()
        thumb.isHidden = !term.canScroll
    }

    func showThumb() {
        placeThumb()
        thumb.opacity = 1
        fade?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.thumb.opacity = 0 }
        fade = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.tick, execute: work)
    }

    /// The screen as a picture: its well, then the terminal's text. For the debug snapshot (a terminal is an AppKit
    /// view inside SwiftUI's layers, which a window's `cacheDisplay` leaves out) and its test.
    func snapshot() -> NSImage {
        layoutSubtreeIfNeeded()
        let well = layer?.backgroundColor.flatMap { NSColor(cgColor: $0) } ?? .black
        let text = term.flatMap { term -> NSImage? in
            guard let rep = term.bitmapImageRepForCachingDisplay(in: term.bounds) else { return nil }
            term.cacheDisplay(in: term.bounds, to: rep)
            let image = NSImage(size: term.bounds.size)
            image.addRepresentation(rep)
            return image
        }
        let frame = term?.frame ?? .zero
        return NSImage(size: bounds.size, flipped: true) { rect in
            well.setFill()
            rect.fill()
            text?.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { "Terminal screen" }
    override func accessibilityValue() -> Any? {
        let text: String? = MainActor.assumeIsolated {
            lastRead = surface?.visibleText() ?? ""
            lastValue = lastRead
            return surface == nil ? nil : lastRead
        }
        return text
    }

    override func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        guard let text = accessibilitySelectedText else { return }
        MainActor.assumeIsolated {
            guard !holdsScreenLine(text) else { return }
            surface?.type(text)
        }
    }

    /// A tool that sets the whole value sends what it read with its words at the end: only the words are typed. Any
    /// other value, also one that only begins with what the tool last wrote, is typed only as one line that holds no
    /// line of the screen. Words put before the blank lines that end the screen are dropped so (accepted).
    override func setAccessibilityValue(_ accessibilityValue: Any?) {
        guard let value = accessibilityValue as? String else { return }
        MainActor.assumeIsolated {
            let grows = !lastValue.isEmpty && value.hasPrefix(lastValue)
            // After a short write of its own, a value that grows from it may be the screen's old output.
            let onRead = grows && !lastRead.isEmpty && lastValue.hasPrefix(lastRead)
            guard onRead || (!value.contains(where: \.isNewline) && !holdsScreenLine(value)) else { return }
            let text = grows ? String(value.dropFirst(lastValue.count)) : value
            lastValue = value
            surface?.type(text)
        }
    }

    private func holdsScreenLine(_ value: String) -> Bool {
        let value = TerminalSurface.plain(value)
        return lastRead.split(whereSeparator: \.isNewline).contains {
            let line = TerminalSurface.plain(String($0)).trimmingCharacters(in: .whitespaces)
            return !line.isEmpty && value.contains(line)
        }
    }
}
