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
    @Environment(\.corePalette) private var palette
    @Environment(\.isEnabled) private var enabled
    @Environment(\.coreForcedInteraction) private var forced
    @FocusState private var focused: Bool

    public init(
        _ label: String?, placeholder: String, text: Binding<String>, error: String? = nil,
        design: Font.Design = .default
    ) {
        self.design = design
        self.label = label
        self.placeholder = placeholder
        self._text = text
        self.error = error
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            if let label { CoreFieldLabel(label) }
            TextEditor(text: $text)
                .coreFont(size: MacTextSize.body, design: design).scrollContentBackground(.hidden)
                .focused($focused).focusEffectDisabled()
                .padding(.horizontal, Space.s2).padding(.vertical, Space.s2)
                .frame(minHeight: Space.s8 * 2, maxHeight: Space.s8 * 5)
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        // TextEditor has no placeholder; drawn where its first line sits.
                        Text(placeholder).coreFont(size: MacTextSize.body, design: design)
                            .foregroundStyle(palette.text2)
                            .padding(.horizontal, Space.s2 + 5).padding(.vertical, Space.s2)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .coreFieldSurface(focused: focused || forced == .focused, error: error != nil)
                .coreDimWhenDisabled(enabled)
                .accessibilityLabel(label ?? placeholder)
            if let error { CoreFieldError(error) }
        }
    }
}
