import SwiftUI

/// One action of a state card or dialog footer.
public struct CoreAction {
    let title: String
    let key: ModalKey?
    let run: () -> Void
    public init(_ title: String, key: ModalKey? = nil, run: @escaping () -> Void) {
        self.title = title
        self.key = key
        self.run = run
    }
}

/// What a screen shows when it has nothing, is loading, or failed: an icon, a title, one plain line, then the actions with
/// the secondary on the left and the primary on the right. The one card for empty, error and offline states.
public struct CoreStateCard<Extra: View>: View {
    let symbol: String
    let title: String
    let line: String
    let secondary: CoreAction?
    let primary: CoreAction?
    let extra: Extra
    @Environment(\.corePalette) private var palette
    /// `extra` is a control that is not a plain action (a menu), shown between the line and the actions.
    public init(
        symbol: String, title: String, line: String, secondary: CoreAction? = nil, primary: CoreAction? = nil,
        @ViewBuilder extra: () -> Extra
    ) {
        self.extra = extra()
        self.symbol = symbol
        self.title = title
        self.line = line
        self.secondary = secondary
        self.primary = primary
    }
    public var body: some View {
        VStack(spacing: Space.s3) {
            Image(systemName: symbol).coreFont(size: MacTextSize.large, weight: .semibold)
                .foregroundStyle(palette.text2).accessibilityHidden(true)
            Text(title).coreFont(size: MacTextSize.title, weight: .semibold).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(line).foregroundStyle(palette.text2).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            extra
            if secondary != nil || primary != nil {
                CoreDialogFooter(cancel: secondary, primary: primary)
            }
        }
        .padding(Space.s5)
        .frame(maxWidth: Space.s8 * 11)
        .coreWell()
        .accessibilityElement(children: .contain)
    }
}

extension CoreStateCard where Extra == EmptyView {
    public init(symbol: String, title: String, line: String, secondary: CoreAction? = nil, primary: CoreAction? = nil) {
        self.init(symbol: symbol, title: title, line: line, secondary: secondary, primary: primary) { EmptyView() }
    }
}

/// The one dialog footer: the way back on the left (`Cancel esc` unless the caller names another action), the main action on
/// the right with its key. `danger` makes the primary the red button; `enabled: false` dims it and stops its key (and
/// Return) from running it; `busy` keeps the label and breathes the button, and ignores a second press. `why` is the reason a disabled primary is
/// disabled: a quiet line beside it and its hover help. `enabled` only governs the primary; `alternate` stays usable. Keys: `.cancel` (esc), `.primary` (⏎),
/// `.command` (⌘⏎, for an action that removes something), `.escape` (esc without the keycap, for "Keep it").
public struct CoreDialogFooter: View {
    let cancel: CoreAction?
    let primary: CoreAction?
    let alternate: CoreAction?
    let danger: Bool
    let busy: Bool
    let enabled: Bool
    let why: String?
    /// `alternate` is a second, quieter action just left of the primary (for example "Try again" beside the real fix).
    public init(
        cancel: CoreAction?, primary: CoreAction?, alternate: CoreAction? = nil, danger: Bool = false,
        busy: Bool = false, enabled: Bool = true,
        why: String? = nil
    ) {
        self.why = why
        self.alternate = alternate
        self.cancel = cancel
        self.primary = primary
        self.danger = danger
        self.busy = busy
        self.enabled = enabled
    }
    public var body: some View {
        HStack(spacing: Space.s2) {
            if let cancel {
                Button(cancel.title, action: cancel.run).buttonStyle(CoreButtonStyle(.secondary))
                    .modifier(OptionalKey(key: cancel.key))
            }
            Spacer(minLength: Space.s3)
            if let why, !enabled, !busy {
                Text(why).foregroundStyle(GlassInk.secondary).lineLimit(1).truncationMode(.tail)
                    .transition(.opacity).accessibilityLabel(why)
            }
            if let alternate {
                Button(alternate.title) { if !busy { alternate.run() } }.buttonStyle(CoreButtonStyle(.secondary))
                    .modifier(OptionalKey(key: alternate.key))
            }
            if let primary {
                Button(primary.title) { if !busy { primary.run() } }
                    .buttonStyle(CoreButtonStyle(danger ? .danger : .prominent, busy: busy))
                    .modifier(OptionalKey(key: primary.key))
                    .disabled(!enabled).help(!enabled ? why ?? "" : "")
            }
        }
        .animation(Motion.out(Motion.ui), value: why)
    }
}

private struct OptionalKey: ViewModifier {
    let key: ModalKey?
    @ViewBuilder func body(content: Content) -> some View {
        if let key { content.coreShortcut(key) } else { content }
    }
}

/// A placeholder block for content on its way: a soft well in whatever shape you pass, breathing between 0.5 and 1 opacity
/// (under Reduce Motion it breathes 1 to 0.6 on the slower fade instead). Size it with a frame.
public struct CoreSkeleton<S: Shape>: View {
    let shape: S
    @State private var beat = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    public init(_ shape: S) { self.shape = shape }
    public var body: some View {
        shape.fill(GlassInk.wellHover)
            .opacity(reduce || beat ? 1 : 0.5)
            .animation(reduce ? nil : .easeInOut(duration: Motion.tick).repeatForever(autoreverses: true), value: beat)
            .onAppear { beat = true }
            .coreBreathing(reduce)
            .accessibilityHidden(true)
    }
}

extension CoreSkeleton where S == RoundedRectangle {
    public init() { self.init(coreShape(Radius.control)) }
}
