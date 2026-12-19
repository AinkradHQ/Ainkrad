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
    let prefix: String?
    /// Dots while typing (`CoreSecureField`).
    var secure = false
    /// The caller's focus, when it moves the cursor in (`focused(by:)`); else the field keeps its own.
    var focus: FocusState<Bool>.Binding?
    @Environment(\.corePalette) private var palette
    @FocusState private var ownFocus: Bool
    /// The prefix's width and its gap; none without one.
    @State private var prefixWidth: CGFloat = 0
    private var focused: Bool { focus?.wrappedValue ?? ownFocus }

    /// Lets the caller put the cursor in the field (an inline rename that opens ready to type).
    public func focused(by binding: FocusState<Bool>.Binding) -> CoreTextField {
        var field = self
        field.focus = binding
        return field
    }

    public init(
        _ label: String, placeholder: String, text: Binding<String>, error: String? = nil, mono: Bool = false,
        big: Bool = false, suffix: String? = nil, prefix: String? = nil
    ) {
        self.prefix = prefix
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

    @ViewBuilder private var entry: some View {
        if secure { SecureField("", text: $text) } else { TextField("", text: $text) }
    }

    public var body: some View {
        // An empty label draws none (a card that already names the field), and VoiceOver reads the placeholder.
        CoreFormField(label: label.isEmpty ? nil : label, error: error) {
            Group {
                if let focus {
                    entry.focused(focus)
                } else {
                    entry.focused($ownFocus)
                }
            }
            .textFieldStyle(.plain)
            .coreFont(size: fieldSize, design: fieldDesign)
            // What was typed is always the primary ink, never the ink around the field (a sheet tints its content
            // secondary): only the placeholder is the quiet one.
            .foregroundStyle(palette.text)
            .multilineTextAlignment(big ? .center : .leading)
            .coreFieldPlaceholder(
                placeholder, empty: text.isEmpty, size: fieldSize, design: fieldDesign,
                alignment: big ? .center : .leading
            )
            .autocorrectionDisabled()
            // A word the value follows, in the quiet ink, as typed before it ("ssh" before an address).
            // No prefix (or one taken away): no room kept for it.
            .padding(.leading, prefix == nil ? 0 : prefixWidth)
            .overlay(alignment: .leading) {
                if let prefix {
                    Text(prefix).coreFont(size: fieldSize, design: fieldDesign).foregroundStyle(palette.text2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.width
                        } action: {
                            prefixWidth = $0 + Space.s2
                        }
                }
            }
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
