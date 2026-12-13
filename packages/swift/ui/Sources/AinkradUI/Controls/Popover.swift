import SwiftUI

#if os(macOS)
import AppKit
#endif

extension View {
    /// A glass popover: the dropdown's panel (same frame, shadow and menu layer, below or above wherever it fits) for
    /// richer content than menu rows — a title, chips, buttons, a field. Esc or a click outside closes it.
    /// `height` is the panel's height before it is drawn, which decides below or above.
    public func corePopover<Panel: View>(
        isPresented: Binding<Bool>, height: CGFloat, @ViewBuilder content: @escaping () -> Panel
    ) -> some View {
        modifier(CorePopover(isPresented: isPresented, height: height, panel: content))
    }
}

private struct CorePopover<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let height: CGFloat
    let panel: () -> Panel
    @Environment(\.coreMenuHost) private var host
    @State private var id = UUID()
    @State private var triggerFrame = CGRect.zero
    @State private var panelFrame = CGRect.zero
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { g in
                    Color.clear.onChange(of: g.frame(in: .global), initial: true) { _, f in triggerFrame = f }
                }
            )
            .anchorPreference(key: MenuRequestKey.self, value: .bounds) { a in
                isPresented && host ? [MenuRequest(id: id, anchor: a, height: height, panel: AnyView(framed))] : []
            }
            // No menu layer above: the panel opens in place, under the view.
            .overlay(alignment: .bottomLeading) {
                if isPresented && !host { framed.alignmentGuide(.bottom) { d in d[.top] - Space.s1 } }
            }
            .animation(Motion.out(Motion.ui), value: isPresented)
            .onChange(of: isPresented) { _, now in now ? watchClicks() : stop() }
            .onDisappear { stop() }
            .coreEscape(active: isPresented) {
                isPresented = false
                return true
            }
    }

    private var framed: some View {
        panel()
            .padding(Space.s3)
            .fixedSize(horizontal: false, vertical: true)
            .coreFrame(radius: Radius.cardMac + Space.s1)
            .shadow(color: GlassInk.shade(0.3), radius: 24, y: 8)
            .background(
                GeometryReader { g in
                    Color.clear.onChange(of: g.frame(in: .global), initial: true) { _, f in panelFrame = f }
                }
            )
            .accessibilityElement(children: .contain)
    }

    /// A click outside both the view and the panel closes it and still reaches what was clicked, as the dropdown's does.
    private func watchClicks() {
        #if os(macOS)
        guard monitor == nil else { return }
        let home = NSApp.keyWindow?.windowNumber
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { e in
            if e.window?.windowNumber != home {
                isPresented = false
                return e
            }
            let height = e.window?.contentView?.bounds.height ?? 0
            let p = CGPoint(x: e.locationInWindow.x, y: height - e.locationInWindow.y)
            if e.type == .scrollWheel {
                if !panelFrame.contains(p) { isPresented = false }
            } else if !triggerFrame.contains(p) && !panelFrame.contains(p) {
                isPresented = false
            }
            return e
        }
        #endif
    }

    private func stop() {
        #if os(macOS)
        if let monitor { NSEvent.removeMonitor(monitor) }
        #endif
        monitor = nil
    }
}
