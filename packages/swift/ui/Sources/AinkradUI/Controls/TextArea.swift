import SwiftUI

/// A text field of several lines: the same surface, label and error as `CoreTextField`. It grows with the text from two
/// to five lines' worth of height, then scrolls. `design: .monospaced` is for keys and PEM blocks. `label: nil` when the
/// form names the field elsewhere.
public struct CoreTextArea: View {
    let label: String?
    let placeholder: String
    @Binding var text: String
    let error: String?
    let design: Font.Design
    let autocorrects: Bool
    @FocusState private var focused: Bool

    public init(
        _ label: String?, placeholder: String, text: Binding<String>, error: String? = nil,
        design: Font.Design = .default, autocorrects: Bool = true
    ) {
        self.autocorrects = autocorrects
        self.design = design
        self.label = label
        self.placeholder = placeholder
        self._text = text
        self.error = error
    }

    public var body: some View {
        CoreFormField(label: label, error: error) {
            // A secret or a key pasted in is never corrected as you type (`autocorrects: false`). macOS may still
            // underline words: SwiftUI's TextEditor has no switch for that.
            TextEditor(text: $text)
                .autocorrectionDisabled(!autocorrects)
                .coreFont(size: MacTextSize.body, design: design).scrollContentBackground(.hidden)
                // Typed text in the primary ink whatever surrounds the field; only the placeholder is quiet.
                .foregroundStyle(GlassInk.primary)
                // TextEditor has no placeholder; drawn where its first line sits (the editor indents its text 5 pt).
                .coreFieldPlaceholder(
                    placeholder, empty: text.isEmpty, size: MacTextSize.body, design: design, alignment: .topLeading,
                    lines: nil, inset: 5
                )
                .focused($focused).focusEffectDisabled()
                .padding(.horizontal, Space.s2).padding(.vertical, Space.s2)
                .frame(minHeight: Space.s8 * 2, maxHeight: Space.s8 * 5)
                .fixedSize(horizontal: false, vertical: true)
                .coreFieldSurface(focused: focused, error: error != nil)
                .accessibilityLabel(label ?? placeholder)
        }
    }
}
