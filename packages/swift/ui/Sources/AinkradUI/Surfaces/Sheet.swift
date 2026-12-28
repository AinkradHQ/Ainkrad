import SwiftUI

/// A modal's content: title, body, footer, in the one modal frame (`coreModal` shows it; Esc closes it).
public struct CoreSheet<Content: View, Footer: View>: View {
    let title: String
    let symbol: String?
    let subtitle: String?
    let hue: Hue
    let content: Content
    let footer: Footer
    let width: CGFloat
    @Environment(\.corePalette) private var palette

    public init(
        _ title: String, symbol: String?, hue: Hue = .accent, subtitle: String? = nil,
        width: CGFloat = CoreModalWidth.regular, @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer
    ) {
        self.subtitle = subtitle
        self.width = width
        self.title = title
        self.symbol = symbol
        self.hue = hue
        self.content = content()
        self.footer = footer()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            ModalHeader(title, symbol: symbol, hue: hue, subtitle: subtitle)
            content.coreFont(size: MacTextSize.body).foregroundStyle(palette.text2)
            // Right-aligned by default; a footer that holds a Spacer spreads its buttons to both edges.
            HStack(spacing: Space.s2) { footer }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .coreModalFrame(width: width)
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// Presents a confirmation over the window: Esc cancels, Return runs the highlighted choice, which starts on Cancel, so
    /// Return is never a trap. Closing (Esc, Cancel or confirm) returns focus to where it was.
    public func coreConfirm(
        _ title: String, isPresented: Binding<Bool>, message: String, confirmTitle: String, destructive: Bool = false,
        onConfirm: @escaping () -> Void
    ) -> some View {
        coreModal(isPresented: isPresented) {
            ConfirmCard(
                title: title, message: message,
                choices: ConfirmChoice.cancelAndConfirm(
                    confirmTitle, destructive: destructive, isPresented: isPresented, onConfirm: onConfirm),
                cancel: { isPresented.wrappedValue = false }
            )
        }
    }
}

@MainActor
extension ConfirmChoice {
    /// Cancel, and the action. The action runs before the confirm closes: closing often clears what the action
    /// needs (the account a Log Out is for).
    static func cancelAndConfirm(
        _ confirmTitle: String, destructive: Bool, isPresented: Binding<Bool>, onConfirm: @escaping () -> Void
    ) -> [ConfirmChoice] {
        [
            ConfirmChoice("Cancel", symbol: "arrow.uturn.backward") { isPresented.wrappedValue = false },
            ConfirmChoice(confirmTitle, symbol: destructive ? "trash" : "checkmark", destructive: destructive) {
                onConfirm()
                isPresented.wrappedValue = false
            },
        ]
    }
}
