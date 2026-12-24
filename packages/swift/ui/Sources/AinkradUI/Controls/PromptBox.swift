import SwiftUI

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
/// Return sends and ⇧Return or ⌥Return makes a new line, or ⌘Return sends (`sendKey`). The send button dims while there is nothing to send. One field surface holds
/// it all, so the tools read as part of the box.
public struct CorePromptBox<Tools: View, Trailing: View>: View {
    let placeholder: String
    @Binding var text: String
    let minHeight: CGFloat
    let busy: Bool
    let sendKey: CoreSendKey
    let focus: FocusState<Bool>.Binding?
    let send: () -> Void
    let tools: Tools
    let trailing: Trailing
    @FocusState private var ownFocus: Bool

    /// - Parameters:
    ///   - minHeight: the text's height while empty; it grows with the text to about eight lines, then scrolls.
    ///   - busy: sending; the button breathes and ignores a second press.
    ///   - sendKey: Return or ⌘Return sends.
    ///   - tools: pickers at the bottom left (agent, mode).
    ///   - trailing: anything before the send button (Stop, "More options…").
    public init(
        _ placeholder: String, text: Binding<String>, minHeight: CGFloat = Space.s8, busy: Bool = false,
        sendKey: CoreSendKey = .return, focus: FocusState<Bool>.Binding? = nil, send: @escaping () -> Void,
        @ViewBuilder tools: () -> Tools,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.placeholder = placeholder
        self._text = text
        self.minHeight = minHeight
        self.busy = busy
        self.sendKey = sendKey
        self.focus = focus
        self.send = send
        self.tools = tools()
        self.trailing = trailing()
    }

    private var focused: Bool { focus?.wrappedValue ?? ownFocus }
    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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
