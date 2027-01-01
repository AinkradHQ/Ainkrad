import SwiftUI

#if os(macOS)
import AppKit
#endif

/// How far TextEditor indents its first line: the placeholder sits there too.
private let editorInset: CGFloat = 5
/// The tallest the text gets, about eight lines, before it scrolls.
private let maxTextHeight: CGFloat = Space.s8 * 6

/// Which keys send what is written in a `CorePromptBox`: Return (⇧Return or ⌥Return makes a new line), or ⌘Return
/// (Return makes a new line).
public enum CoreSendKey: String, Sendable, CaseIterable {
    case `return`, commandReturn

    /// The keys as a keycap shows them.
    public var keys: String { self == .return ? "↩" : "⌘↩" }

    /// Whether a Return pressed with `modifiers` sends.
    public func sends(_ modifiers: EventModifiers) -> Bool {
        switch self {
        case .return: modifiers.isDisjoint(with: [.shift, .option])
        case .commandReturn: modifiers.contains(.command)
        }
    }
}

/// Where a person writes to an agent: several lines of text over a row of tools, with the send button at the right end.
/// Return sends and ⇧Return or ⌥Return makes a new line, or ⌘Return sends (`sendKey`). The send button dims while
/// there is nothing to send. One field surface holds it all, so the tools read as part of the box. Its owner can take
/// what ⌘V would paste (`paste`) when that is something a text field has no use for, like a copied image.
public struct CorePromptBox<Tools: View, Trailing: View>: View {
    let placeholder: String
    @Binding var text: String
    let minHeight: CGFloat
    let busy: Bool
    let sendKey: CoreSendKey
    let focus: FocusState<Bool>.Binding?
    let attached: Bool
    let paste: (() -> Bool)?
    let send: () -> Void
    let tools: Tools
    let trailing: Trailing
    @FocusState private var ownFocus: Bool

    /// - Parameters:
    ///   - minHeight: the text's height while empty; it grows with the text to about eight lines, then scrolls.
    ///   - busy: sending; the button breathes and ignores a second press.
    ///   - sendKey: Return or ⌘Return sends.
    ///   - attached: something goes with the text (an image, a file), so it can be sent without words.
    ///   - paste: asked on ⌘V before the text takes it; true when it took what was copied itself.
    ///   - tools: pickers at the bottom left (agent, mode).
    ///   - trailing: anything before the send button (Stop, "More options…").
    public init(
        _ placeholder: String, text: Binding<String>, minHeight: CGFloat = Space.s8, busy: Bool = false,
        sendKey: CoreSendKey = .return, focus: FocusState<Bool>.Binding? = nil, attached: Bool = false,
        paste: (() -> Bool)? = nil, send: @escaping () -> Void,
        @ViewBuilder tools: () -> Tools,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.placeholder = placeholder
        self._text = text
        self.minHeight = minHeight
        self.busy = busy
        self.sendKey = sendKey
        self.focus = focus
        self.attached = attached
        self.paste = paste
        self.send = send
        self.tools = tools()
        self.trailing = trailing()
    }

    private var focused: Bool { focus?.wrappedValue ?? ownFocus }
    private var empty: Bool { !attached && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            editor
            HStack(spacing: Space.s1) {
                tools
                Spacer(minLength: Space.s2)
                trailing
                sendButton
            }
        }
        .padding(Space.s2)
        .coreFieldSurface(focused: focused, radius: Radius.cardMac)
    }

    @ViewBuilder private var editor: some View {
        let base = TextEditor(text: $text)
            .coreFont(size: MacTextSize.body)
            .foregroundStyle(GlassInk.primary)
            .scrollContentBackground(.hidden)
            // TextEditor has no placeholder; drawn where its first line sits.
            .coreFieldPlaceholder(
                placeholder, empty: text.isEmpty, size: MacTextSize.body, alignment: .topLeading, lines: nil,
                inset: editorInset
            )
            .focusEffectDisabled()
            .onKeyPress(.return, phases: .down) { press in
                guard sendKey.sends(press.modifiers) else { return .ignored }
                submit()
                return .handled
            }
            .frame(minHeight: minHeight, maxHeight: maxTextHeight)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Space.s1)
            #if os(macOS)
        .background { if let paste { PasteCatcher(writing: focused, paste: paste) } }
            #endif
            .accessibilityLabel(placeholder)
        if let focus { base.focused(focus) } else { base.focused($ownFocus) }
    }

    private var sendButton: some View {
        Button(action: submit) {
            Image(systemName: "arrow.up").coreFont(size: MacTextSize.body, weight: .semibold)
        }
        .buttonStyle(CoreButtonStyle(empty ? .secondary : .prominent, size: .medium, busy: busy))
        .disabled(empty)
        .help(sendKey == .return ? "Send (Return)" : "Send (⌘Return)")
        .accessibilityLabel("Send")
    }

    private func submit() {
        guard !empty, !busy else { return }
        send()
    }
}

#if os(macOS)
/// Sits behind the text and hears ⌘V before the text view does: AppKit asks every view of the key window about a key
/// equivalent before the menu bar's Paste gets it.
// ponytail: the keys only. Edit > Paste picked with the mouse still goes to the text view.
struct PasteCatcher: NSViewRepresentable {
    /// The box's text has the cursor.
    let writing: Bool
    let paste: () -> Bool

    func makeNSView(context: Context) -> Catcher { Catcher() }

    func updateNSView(_ view: Catcher, context: Context) {
        view.writing = writing
        view.paste = paste
    }

    final class Catcher: NSView {
        var writing = false
        var paste: () -> Bool = { false }
        /// The V key's code, for an input source that types no Latin letter there.
        private static let vKey: UInt16 = 9

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let keys = event.modifierFlags.intersection([.command, .shift, .option, .control])
            // ⌘V by its letter, or by the V key when the input source types no Latin letter there (Arabic types "ر");
            // never by the code alone, which is another letter on other layouts.
            let letter = event.charactersIgnoringModifiers?.lowercased()
            let isPaste = letter == "v" || (event.keyCode == Self.vKey && letter?.first?.isASCII != true)
            // Only while this box's own text is written in: a window holds other fields, and other screens under
            // this one. A held key pastes once.
            guard event.type == .keyDown, !event.isARepeat, keys == .command, isPaste, writing,
                window?.firstResponder is NSTextView, paste()
            else { return super.performKeyEquivalent(with: event) }
            return true
        }
    }
}
#endif
