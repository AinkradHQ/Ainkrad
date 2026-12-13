import SwiftUI

/// A one-line text field in a rounded-rect well, with its label above and an error below.
/// States: rest, hover, focus (a lighter well and an edge), error, disabled.
public struct CoreTextField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    let error: String?
    let mono: Bool
    let big: Bool
    let suffix: String?
    /// Dots while typing (`CoreSecureField`).
    var secure = false
    @Environment(\.corePalette) private var palette
    @FocusState private var focused: Bool

    public init(
        _ label: String, placeholder: String, text: Binding<String>, error: String? = nil, mono: Bool = false,
        big: Bool = false, suffix: String? = nil
    ) {
        self.label = label
        self.placeholder = placeholder
        self._text = text
        self.error = error
        self.mono = mono
        self.big = big
        self.suffix = suffix
    }

    private var fieldSize: CGFloat { mono ? (big ? MacTextSize.large : MacTextSize.title) : MacTextSize.body }
    private var fieldDesign: Font.Design { mono ? .monospaced : .default }

    public var body: some View {
        // An empty label draws none (a card that already names the field), and VoiceOver reads the placeholder.
        CoreFormField(label: label.isEmpty ? nil : label, error: error) {
            Group {
                if secure { SecureField("", text: $text) } else { TextField("", text: $text) }
            }
            .textFieldStyle(.plain)
            .coreFont(size: fieldSize, design: fieldDesign)
            .multilineTextAlignment(big ? .center : .leading)
            .coreFieldPlaceholder(
                placeholder, empty: text.isEmpty, size: fieldSize, design: fieldDesign,
                alignment: big ? .center : .leading
            )
            .autocorrectionDisabled()
            .focused($focused)
            .padding(.horizontal, Space.s3)
            .frame(minHeight: big ? MacSize.controlLg + Space.s3 : MacSize.controlLg)
            .overlay(alignment: .trailing) {
                if let suffix {
                    Text(suffix).coreFont(size: MacTextSize.meta, design: .monospaced)
                        .foregroundStyle(palette.text2).padding(.trailing, Space.s3).allowsHitTesting(false)
                }
            }
            .coreFieldSurface(focused: focused, error: error != nil)
            .accessibilityLabel(label.isEmpty ? placeholder : label)
        }
    }
}

/// A one-line field for a value that goes in and never comes back: dots while typing, no show, no copy. The well, label,
/// focus and error line of `CoreTextField`. The text lives only in the binding the caller gives it.
public struct CoreSecureField: View {
    let field: CoreTextField
    public init(_ label: String, placeholder: String, text: Binding<String>, error: String? = nil) {
        var field = CoreTextField(label, placeholder: placeholder, text: text, error: error)
        field.secure = true
        self.field = field
    }
    public var body: some View { field }
}
