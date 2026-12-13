import SwiftUI

/// How wide a `CoreSheet` is: a short form, or a sheet that lists things (New Project).
public enum CoreSheetWidth {
    public static let narrow: CGFloat = Space.s8 * 11
    public static let wide: CGFloat = Space.s8 * 17 + Space.s4
}

/// Sheet content: title, body, footer. Esc closes (the system sheet returns focus to the control that opened it).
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
        width: CGFloat = CoreSheetWidth.narrow, @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer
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
        .padding(Space.s5)
        .frame(width: width)
        .coreFrame(radius: Radius.pane)
        .coreModalEntrance()
        .presentationBackground(.clear)
        // A sheet inherits the theme from where it is presented, but not the window's menu layer: preferences do not
        // cross into a sheet, so its dropdowns need their own.
        .coreMenuLayer()
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// Presents a confirmation as a sheet: Esc cancels, Return runs the highlighted choice, which starts on Cancel, so
    /// Return is never a trap. Closing (Esc, Cancel or confirm) returns focus to where it was.
    public func coreConfirm(
        _ title: String, isPresented: Binding<Bool>, message: String, confirmTitle: String, destructive: Bool = false,
        onConfirm: @escaping () -> Void
    ) -> some View {
        sheet(isPresented: isPresented) {
            ConfirmCard(
                title: title, message: message,
                choices: [
                    ConfirmChoice("Cancel", symbol: "arrow.uturn.backward") { isPresented.wrappedValue = false },
                    ConfirmChoice(confirmTitle, symbol: destructive ? "trash" : "checkmark", destructive: destructive) {
                        isPresented.wrappedValue = false
                        onConfirm()
                    },
                ], cancel: { isPresented.wrappedValue = false }
            )
            .presentationBackground(.clear)
        }
    }
}
