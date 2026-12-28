import AinkradUI
import SwiftUI

/// Focus's layer over the terminal: the entry hint and quiet bell toasts at the top right. Nothing else shows over the
/// terminal, not even on hover: the header and the list come back only when Focus ends. Reduce Motion: fades.
struct TerminalFocusLayer: View {
    @Environment(TerminalsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            if model.focusHint {
                hint.frame(maxWidth: .infinity).padding(.top, Space.s4)
                    .transition(.opacity.combined(with: .offset(y: coreMove(reduce, -Space.s1h))))
            }
            if let toast = model.focusToast {
                bellToast(toast).frame(maxWidth: .infinity, alignment: .trailing).padding(Space.s4)
                    .transition(.opacity.combined(with: .offset(y: coreMove(reduce, -Space.s1h))))
            }
        }
        .coreAnimation(Motion.out(Motion.ui), value: model.focusHint)
        .coreAnimation(Motion.out(Motion.ui), value: model.focusToast)
    }

    /// The entry hint, as the app's toast.
    private var hint: some View {
        CoreToast(
            ToastItem(
                "Focus: \(TerminalKey.focus.keys) or Esc to leave", kind: .info,
                action: .custom("Leave") { [model] in model.setFocus(false) })
        ) { model.focusHint = false }
        .fixedSize()
    }

    /// A bell in Focus, as the app's toast: the terminal's name and last line, and Show.
    private func bellToast(_ toast: FocusToast) -> some View {
        CoreToast(
            ToastItem(
                toast.words, kind: .info,
                action: .custom("Show") { [model] in model.show(toast.id) })
        ) { model.focusToast = nil }
        .frame(maxWidth: TerminalMetrics.focusToast)
        .fixedSize(horizontal: false, vertical: true)
    }
}
