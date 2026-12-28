import SwiftUI

/// A search field with no label: a magnifier, the words, then the keys that focus it, or a clear button once there is
/// text. Sits on the one field surface, so it looks like every other field. Esc clears it; a second Esc leaves it.
public struct CoreSearchField: View {
    let prompt: String
    @Binding var text: String
    let keys: String?
    let focus: FocusState<Bool>.Binding?
    let height: CGFloat
    @FocusState private var ownFocus: Bool

    /// - Parameters:
    ///   - keys: the shortcut that focuses it, shown as a keycap while it is empty ("⌘F").
    ///   - focus: lets the owner focus it from a shortcut; it keeps its own focus otherwise.
    ///   - height: `MacSize.controlMd`, or `controlLg` beside large buttons (a page header).
    public init(
        _ prompt: String, text: Binding<String>, keys: String? = nil, focus: FocusState<Bool>.Binding? = nil,
        height: CGFloat = MacSize.controlMd
    ) {
        self.height = height
        self.prompt = prompt
        self._text = text
        self.keys = keys
        self.focus = focus
    }

    private var focused: Bool { focus?.wrappedValue ?? ownFocus }

    public var body: some View {
        HStack(spacing: Space.s2) {
            Image(systemName: "magnifyingglass").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                .accessibilityHidden(true)
            field
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark").coreFont(size: MacTextSize.meta, weight: .semibold)
                }
                .buttonStyle(CoreQuietPressStyle())
                .foregroundStyle(GlassInk.tertiary)
                .help("Clear the search")
                .accessibilityLabel("Clear the search")
            } else if let keys, !focused {
                CoreKeycap(keys)
            }
        }
        .padding(.leading, Space.s3)
        .padding(.trailing, Space.s2)
        .frame(height: height)
        .coreFieldSurface(focused: focused)
    }

    @ViewBuilder private var field: some View {
        // The prompt is drawn by `coreFieldPlaceholder`, in the field's own ink.
        let base = TextField("", text: $text)
            .textFieldStyle(.plain)
            .coreFont(size: MacTextSize.body)
            .foregroundStyle(GlassInk.primary)
            .coreFieldPlaceholder(prompt, empty: text.isEmpty, size: MacTextSize.body)
            .autocorrectionDisabled()
            .onKeyPress(.escape) {
                guard text.isEmpty else {
                    text = ""
                    return .handled
                }
                // The second Esc leaves the field, and still reaches whoever closes on Esc (a sheet, the shell).
                if let focus { focus.wrappedValue = false } else { ownFocus = false }
                return .ignored
            }
            .accessibilityLabel(prompt)
        if let focus { base.focused(focus) } else { base.focused($ownFocus) }
    }
}
