import AinkradUI
import AppKit
import SwiftUI

/// Focus's layer over the terminal: the entry hint, the edges that reveal the header (top) and the rail (left) as
/// floating glass, and quiet bell toasts at the top right. A reveal hides 1.5 s after the pointer leaves it. Nothing
/// follows the pointer: an edge only shows or hides a panel, like the full-screen menu bar. Reduce Motion: fades.
struct TerminalFocusLayer: View {
    let width: TerminalWidth
    @Environment(TerminalsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var reveal: Edge?
    @State private var hide: Task<Void, Never>?

    enum Edge { case top, left }

    /// How thick the edge that reveals is, and how long a reveal stays after the pointer leaves.
    private static let edge = Space.s2
    private static let linger = TerminalMetrics.linger

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            // The edges: they only watch the pointer, so a click there still reaches the terminal.
            EdgeTracker { inside in inside ? show(.top) : stay(false) }
                .frame(height: Self.edge).frame(maxWidth: .infinity)
            EdgeTracker { inside in inside ? show(.left) : stay(false) }
                .frame(width: Self.edge).frame(maxHeight: .infinity)
            if reveal == .top, let current = model.current {
                TerminalHeader(item: current, width: width)
                    .padding(.horizontal, Space.s2)
                    .padding(.top, Space.s2)
                    .coreFrame(radius: Radius.cardMac)
                    .padding(Space.s1h)
                    .onHover(perform: stay)
                    .transition(.opacity.combined(with: .offset(y: coreMove(reduce, -Space.s3))))
            }
            if reveal == .left, width != .narrow {
                TerminalRail()
                    .frame(width: TerminalMetrics.rail)
                    .frame(maxHeight: .infinity)
                    .coreFrame(radius: Radius.pane)
                    .padding(Space.s1h)
                    .onHover(perform: stay)
                    .transition(.opacity.combined(with: .offset(x: coreMove(reduce, -Space.s3))))
            }
            if model.focusHint {
                hint.frame(maxWidth: .infinity).padding(.top, Space.s4 + Space.half)
                    .transition(.opacity.combined(with: .offset(y: coreMove(reduce, -Space.s1h))))
            }
            if let toast = model.focusToast {
                bellToast(toast).frame(maxWidth: .infinity, alignment: .trailing).padding(Space.s4 + Space.half)
                    .transition(.opacity.combined(with: .offset(y: coreMove(reduce, -Space.s1h))))
            }
        }
        .coreAnimation(Motion.out(Motion.ui), value: reveal)
        .coreAnimation(Motion.out(Motion.ui), value: model.focusHint)
        .coreAnimation(Motion.out(Motion.ui), value: model.focusToast)
    }

    private var hint: some View {
        Button {
            model.setFocus(false)
        } label: {
            HStack(spacing: Space.s2) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                Text("Focus").fontWeight(.semibold).foregroundStyle(GlassInk.primary)
                Text("⇧⌘F or Esc to leave").foregroundStyle(GlassInk.secondary)
            }
            .coreFont(size: MacTextSize.detail)
            .padding(.horizontal, Space.s3h)
            .frame(height: TerminalMetrics.focusHint)
            .coreFrame(radius: Radius.control)
        }
        .buttonStyle(CoreQuietPressStyle())
        .help("Leave Focus (⇧⌘F)")
    }

    private func bellToast(_ toast: FocusToast) -> some View {
        Button {
            model.show(toast.id)
            model.focusToast = nil
        } label: {
            HStack(spacing: Space.s2h) {
                Image(systemName: "bell.fill").foregroundStyle(GlassInk.live)
                VStack(alignment: .leading, spacing: Space.half) {
                    Text(toast.title).coreFont(size: MacTextSize.detail, weight: .semibold)
                        .foregroundStyle(GlassInk.primary)
                    Text(toast.line).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary).lineLimit(1)
                }
            }
            .padding(.vertical, Space.s2h)
            .padding(.horizontal, Space.s3h)
            .frame(maxWidth: TerminalMetrics.focusToast, alignment: .leading)
            .coreFrame(radius: Radius.cardMac)
        }
        .buttonStyle(CoreQuietPressStyle())
        .accessibilityLabel("\(toast.title). \(toast.line)")
        .accessibilityHint("Shows the terminal")
    }

    /// The pointer is at an edge: its panel shows (or stays) while it's there.
    private func show(_ edge: Edge) {
        hide?.cancel()
        if reveal == nil { reveal = edge }
    }

    /// The pointer entered (stays) or left (hides after a moment) a revealed panel.
    private func stay(_ inside: Bool) {
        hide?.cancel()
        guard !inside else { return }
        hide = Task {
            try? await Task.sleep(for: Self.linger)
            guard !Task.isCancelled else { return }
            reveal = nil
        }
    }
}

/// Watches the pointer over a strip without taking clicks: hit testing passes through, a tracking area reports enter
/// and leave.
private struct EdgeTracker: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.changed = changed
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) { view.changed = changed }

    final class TrackingView: NSView {
        var changed: (Bool) -> Void = { _ in }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas { removeTrackingArea(area) }
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { changed(true) }
        override func mouseExited(with event: NSEvent) { changed(false) }
    }
}
