import SwiftUI

/// The password field of a lock screen: no label, centred placeholder, dots while typing, a quiet arrow once there is
/// something to send. Return sends; Escape clears. It nudges each time `refusals` grows (a wrong password).
public struct CorePasswordField: View {
    let placeholder: String
    @Binding var text: String
    let refusals: Int
    let submit: () -> Void
    @FocusState private var focused: Bool

    public init(
        _ placeholder: String, text: Binding<String>, refusals: Int = 0, submit: @escaping () -> Void
    ) {
        self.placeholder = placeholder
        self._text = text
        self.refusals = refusals
        self.submit = submit
    }

    public var body: some View {
        SecureField("", text: $text)
            .textFieldStyle(.plain)
            .coreFont(size: MacTextSize.body)
            .coreFieldPlaceholder(placeholder, empty: text.isEmpty, size: MacTextSize.body, alignment: .center)
            .focused($focused)
            .onSubmit { if !text.isEmpty { submit() } }
            .onKeyPress(.escape) {
                text = ""
                return .handled
            }
            .padding(.leading, Space.s3).padding(.trailing, Space.s8)
            .frame(width: 300, height: MacSize.controlLg)
            .overlay(alignment: .trailing) {
                Button(action: submit) {
                    Image(systemName: "arrow.right").coreFont(size: MacTextSize.meta, weight: .semibold)
                }
                .buttonStyle(CoreQuietButtonStyle())
                .opacity(text.isEmpty ? 0 : 1)
                .disabled(text.isEmpty)
                .padding(.trailing, Space.s2)
                .accessibilityLabel("Unlock")
            }
            .coreFieldSurface(focused: false)
            .coreShake(refusals)
            .onAppear { focused = true }
            .accessibilityLabel(placeholder)
    }
}
