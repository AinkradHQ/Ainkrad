import SwiftUI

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
            .coreWindowFrame($triggerFrame, active: isPresented)
            // Only while open: a closed popover's anchor moved on every frame of a glide too.
            .background {
                if isPresented && host {
                    Color.clear.anchorPreference(key: MenuRequestKey.self, value: .bounds) { a in
                        [MenuRequest(id: id, anchor: a, height: height, panel: AnyView(framed))]
                    }
                }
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
            .coreMenuPanel()
            .coreWindowFrame($panelFrame)
            .accessibilityElement(children: .contain)
    }

    /// Closes on a click outside the view and the panel, or a scroll outside the panel, as the dropdown does.
    private func watchClicks() {
        guard monitor == nil else { return }
        monitor = OutsideClicks.watch(trigger: { triggerFrame }, panel: { panelFrame }) { isPresented = false }
    }

    private func stop() {
        OutsideClicks.stop(monitor)
        monitor = nil
    }
}
