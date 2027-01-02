import SwiftUI

#if canImport(AppKit)
import AppKit
#endif

/// What a toast says by symbol and tone, so the meaning is never colour alone (`shell.js` toast kinds).
public enum ToastKind: Sendable {
    case ok, info, warn, error
    var symbol: String {
        switch self {
        case .ok: "checkmark.circle"
        case .info: "info.circle"
        case .warn: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }
    var tone: Tone {
        switch self {
        case .ok: .positive
        case .info: .neutral
        case .warn: .caution
        case .error: .critical
        }
    }
}

/// A toast's button.
public enum ToastAction: Sendable {
    /// Puts back what was just done: the button reads "Undo" and ⌘Z runs it too.
    case undo(@Sendable @MainActor () -> Void)
    /// Anything else, in its own words ("Retry"); no ⌘Z.
    case custom(String, @Sendable @MainActor () -> Void)

    var title: String {
        switch self {
        case .undo: "Undo"
        case .custom(let title, _): title
        }
    }

    var run: @Sendable @MainActor () -> Void {
        switch self {
        case .undo(let run), .custom(_, let run): run
        }
    }

    var undoes: Bool {
        if case .undo = self { return true }
        return false
    }
}

/// One toast. Every destructive action offers Undo.
public struct ToastItem: Identifiable, Sendable {
    public let id = UUID()
    public let message: String
    public let kind: ToastKind
    public let action: ToastAction?
    /// A second button before `action`, for a toast that offers two ways on ("Open" beside "Undo").
    public let secondary: ToastAction?
    /// Hover help for the message: the technical detail (an id) that the words leave out.
    public let help: String?
    public init(
        _ message: String, kind: ToastKind = .ok, help: String? = nil, action: ToastAction? = nil,
        secondary: ToastAction? = nil
    ) {
        self.message = message
        self.kind = kind
        self.help = help
        self.action = action
        self.secondary = secondary
    }
    /// A toast with a button stays longer than a plain message (prototype: 7 s against 3.5 s).
    public static let plainLifetime: TimeInterval = 3.5
    public static let actionLifetime: TimeInterval = 7
    public var lifetime: TimeInterval { action == nil && secondary == nil ? Self.plainLifetime : Self.actionLifetime }
}

/// The toast surface: a floating glass card with the message and an optional action. `dismiss` runs after the action.
public struct CoreToast: View {
    let item: ToastItem
    let dismiss: () -> Void
    @Environment(\.corePalette) private var palette

    public init(_ item: ToastItem, dismiss: @escaping () -> Void = {}) {
        self.item = item
        self.dismiss = dismiss
    }

    public var body: some View {
        HStack(spacing: Space.s3) {
            ToneGlyph(symbol: item.kind.symbol, ink: palette.tone(item.kind.tone), size: 26)
            Text(item.message).coreFont(size: MacTextSize.body).help(item.help ?? "")
            if let secondary = item.secondary {
                Button(secondary.title) {
                    secondary.run()
                    dismiss()
                }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
            if let action = item.action {
                Button(action.title) {
                    action.run()
                    dismiss()
                }
                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
        }
        .foregroundStyle(GlassInk.primary)
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        // The outer surface, as a menu has: on glass the top bar's tab titles showed through its words.
        .coreFrame(radius: Radius.cardMac)
        .accessibilityElement(children: .contain)
    }
}

private struct ToastHost: ViewModifier {
    @Binding var item: ToastItem?
    /// How far below the window's top it shows: past whatever bar the window has there.
    let top: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// The pointer on a toast holds it open; it counts down again when the pointer leaves.
    @State private var hovering = false
    /// VoiceOver's cursor is on the toast: it stays until the cursor leaves.
    @AccessibilityFocusState private var toastFocused: Bool

    /// With VoiceOver on, a toast stays three times as long: reading it takes longer than a glance.
    private var scale: Double {
        #if canImport(AppKit)
        NSWorkspace.shared.isVoiceOverEnabled ? 3 : 1
        #else
        1
        #endif
    }

    func body(content: Content) -> some View {
        content
            // At the top of the window (Ahmed, 2026-11-16): never over a screen's own controls at the bottom.
            .overlay(alignment: .top) {
                if let item {
                    CoreToast(item) { self.item = nil }
                        .onHover { hovering = $0 }
                        .accessibilityFocused($toastFocused)
                        // It slides down into place, or only fades under Reduce Motion.
                        .padding(.horizontal, Space.s4).padding(.top, top)
                        .transition(
                            .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: coreMove(reduce, -Space.s4))),
                                removal: .opacity)
                        )
                        .task(id: item.id) { AccessibilityNotification.Announcement(item.message).post() }
                        .task(id: "\(item.id)-\(hovering)-\(toastFocused)") {
                            guard !hovering, !toastFocused else { return }
                            try? await Task.sleep(for: .seconds(item.lifetime * scale))
                            if !Task.isCancelled { self.item = nil }
                        }
                }
            }
            .background {
                // ⌘Z undoes the toast that is showing; in a text editor (a field, a web page) it stays the editor's undo.
                if let action = item?.action, action.undoes {
                    Button("Undo") {
                        #if canImport(AppKit)
                        if CoreEscape.isTextEditor(NSApp.keyWindow?.firstResponder) {
                            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                            return
                        }
                        #endif
                        action.run()
                        item = nil
                    }
                    .keyboardShortcut("z", modifiers: .command).opacity(0).accessibilityHidden(true)
                }
            }
            .animation(Motion.calm(item == nil ? Motion.exit(0.25) : Motion.out(Motion.move), reduce), value: item?.id)
    }
}

extension View {
    /// Shows a toast at the top of the window, `top` points down; it leaves on its own after the item's `lifetime`
    /// (longer with an action).
    public func coreToast(_ item: Binding<ToastItem?>, top: CGFloat = Space.s2) -> some View {
        modifier(ToastHost(item: item, top: top))
    }
}
