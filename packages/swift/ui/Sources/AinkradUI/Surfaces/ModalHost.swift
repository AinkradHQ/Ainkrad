import SwiftUI

#if os(macOS)
import AppKit
#endif

/// Every modal in the app is drawn inside the window by one host (Ahmed, 2026-12-22): a macOS sheet in full screen
/// brought back the system's dark title bar strip over the app, and each kind of modal looked a little different. A view
/// asks for one with `coreModal(isPresented:)` or `coreModal(item:)`, as it would for a sheet; the host near the root
/// (`coreModalHost`) dims the window and shows the one opened last, in the environment it was asked from. Esc runs the
/// modal's own Cancel (or closes it), clicks behind it do nothing, and the keyboard goes back where it was when it
/// closes. A modal asked for from inside another modal is not shown: one modal at a time.
struct CoreModalEntry: Identifiable {
    let id: UUID
    /// When it opened: the host shows the latest, wherever its presenter sits in the view tree.
    let order: Int
    let view: AnyView
    let dismiss: @MainActor () -> Void
}

struct CoreModalPreference: PreferenceKey {
    static var defaultValue: [CoreModalEntry] { [] }
    static func reduce(value: inout [CoreModalEntry], nextValue: () -> [CoreModalEntry]) { value += nextValue() }
}

/// How wide a modal is: a short form or a confirmation, or one that lists things (New Project).
public enum CoreModalWidth {
    public static let regular: CGFloat = Space.s8 * 15
    public static let wide: CGFloat = Space.s8 * 17 + Space.s4
}

extension View {
    /// Shows `modal` over the window while `isPresented` is true, as a sheet would; Esc sets it back to false.
    public func coreModal(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(
            ModalPresenter(presented: isPresented.wrappedValue, dismiss: { isPresented.wrappedValue = false }) {
                content()
            })
    }

    /// Shows the modal for `item` while it is set, as a sheet would; Esc clears it. A new item is a new modal.
    public func coreModal<Item: Identifiable>(
        item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View {
        modifier(
            ModalPresenter(presented: item.wrappedValue != nil, dismiss: { item.wrappedValue = nil }) {
                if let value = item.wrappedValue { content(value).id(value.id) }
            })
    }

    /// Draws the modals asked for below it, once, near the root: the window dims by `dim` behind the newest. `changed`
    /// says whether one is up, so the shell can hold its own keys meanwhile.
    public func coreModalHost(dim: Double = 0.3, changed: @escaping @MainActor (Bool) -> Void = { _ in }) -> some View {
        modifier(ModalHost(dim: dim, changed: changed))
    }

    /// Draws the modals asked for inside this view over this view alone (a window on the shell's strip), dimming only
    /// it; they no longer reach the host near the root. A sheet from a tiled window centred on the whole screen, away
    /// from the window that opened it (2026-12-26, his pick).
    public func coreModalArea(dim: Double = 0.3, changed: @escaping @MainActor (Bool) -> Void = { _ in }) -> some View {
        modifier(ModalHost(dim: dim, changed: changed))
            .transformPreference(CoreModalPreference.self) { $0.removeAll() }
    }

    /// The one modal frame: the content padded on the Look's surface, rounded, raised on a deep shadow, and rising in.
    public func coreModalFrame(width: CGFloat = CoreModalWidth.regular) -> some View {
        padding(Space.s6)
            // Narrower where its window is: a fixed width ran past a third-of-the-screen tile.
            .frame(maxWidth: width)
            .coreFrame(radius: Radius.pane)
            .shadow(color: GlassInk.shade(0.35), radius: 40, y: 16)
            .coreModalEntrance()
    }
}

private struct ModalPresenter<Modal: View>: ViewModifier {
    let presented: Bool
    let dismiss: @MainActor () -> Void
    @ViewBuilder let modal: () -> Modal
    /// Where the modal was asked from: its models, theme and settings go with it to the host.
    @Environment(\.self) private var environment
    @State private var id = UUID()
    @State private var order = 0

    func body(content: Content) -> some View {
        let entry =
            presented
            ? CoreModalEntry(
                id: id,
                order: order,
                // The window behind is disabled while a modal is up; the modal itself is not.
                view: AnyView(modal().environment(\.isEnabled, true).environment(\.self, environment)),
                dismiss: dismiss)
            : nil
        return content.transformPreference(CoreModalPreference.self) { entries in
            if let entry { entries.append(entry) }
        }
        .onChange(of: presented, initial: true) {
            if presented {
                ModalOrder.last += 1
                order = ModalOrder.last
            }
        }
        // The screen that asked for it went away (Settings closed): the modal goes with it, and so does its state.
        .onDisappear { if presented { dismiss() } }
    }
}

/// The count of modals opened so far, which orders them (a generic presenter can't hold a static of its own).
@MainActor private enum ModalOrder { static var last = 0 }

private struct ModalHost: ViewModifier {
    let dim: Double
    let changed: @MainActor (Bool) -> Void
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .disabled(open)
            .overlayPreferenceValue(CoreModalPreference.self) { entries in
                ModalLayer(top: entries.max { $0.order < $1.order }, dim: dim) { up in
                    open = up
                    changed(up)
                }
            }
    }
}

private struct ModalLayer: View {
    let top: CoreModalEntry?
    let dim: Double
    let changed: @MainActor (Bool) -> Void
    #if os(macOS)
    @State private var keyboard = KeyboardReturn()
    #endif

    var body: some View {
        ZStack {
            if let top {
                // As behind a sheet: the window waits, and a click on it does nothing.
                Color.black.opacity(dim).contentShape(Rectangle()).onTapGesture {}
                    .accessibilityHidden(true)
                    .transition(.opacity)
                top.view
                    // A margin where the window is narrower than the modal.
                    .padding(Space.s4)
                    .coreEscape {
                        if !Self.runsOwnCancel() { top.dismiss() }
                        return true
                    }
                    .id(top.id)
                    // What the modal asks for itself (a sheet's "Delete…" confirmation) is drawn over it, the whole
                    // layer wide. Its request leaves through this overlay, so the host that drew the modal never saw
                    // it and nothing opened (2027-01-01 walk).
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(ModalHost(dim: dim, changed: { _ in }))
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .coreAnimation(Motion.out(Motion.ui), value: top?.id)
        .onChange(of: top?.id, initial: true) { old, new in
            #if os(macOS)
            if old == nil, new != nil { keyboard.opened() } else if old != nil, new == nil { keyboard.closed() }
            #endif
            changed(new != nil)
        }
    }

    /// Esc is the modal's own Cancel first (Add Machine's "Done" picks the new machine): the key goes to the window's
    /// shortcuts, where only the modal's buttons are enabled. False when none of them takes it.
    private static func runsOwnCancel() -> Bool {
        #if os(macOS)
        guard let event = CoreEscape.shared.event, let window = event.window else { return false }
        return window.performKeyEquivalent(with: event)
        #else
        false
        #endif
    }
}

#if os(macOS)
/// The keyboard while a modal is up: a modal that takes no focus of its own (a confirmation without a field) leaves no
/// key to the view behind it (a terminal), and when the last one closes the keyboard goes back where it was, as after
/// a sheet.
@MainActor
private final class KeyboardReturn {
    private weak var window: NSWindow?
    private weak var responder: NSResponder?

    func opened() {
        guard let window = NSApp.keyWindow else { return }
        let before = window.firstResponder
        self.window = window
        responder = before
        // One turn later the modal has taken focus if it wants it; if not, the view behind lets go of the keyboard.
        Task { @MainActor in
            if window.firstResponder === before { window.makeFirstResponder(nil) }
        }
    }

    func closed() {
        guard let window, let responder else { return }
        if let view = responder as? NSView, view.window !== window { return }
        window.makeFirstResponder(responder)
    }
}
#endif
