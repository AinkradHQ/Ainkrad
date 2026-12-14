import AinkradUI
import SwiftUI

/// Lock: when Ainkrad asks for Touch ID or the Mac password before it shows anything, and how it opens again, each
/// with its picture (the mockup's `lockpv.js`).
struct LockSettings: View {
    @AppStorage(LockWhen.key) private var when = LockWhen.macLocks
    @AppStorage(Prefs.useTouchID) private var touchID: Bool

    var body: some View {
        VStack(spacing: Space.s4) {
            GlassSection(
                "Lock Ainkrad",
                sub: "Touch ID or your Mac password opens it. Your AI Sessions keep working while it's locked.",
                symbol: "lock", hue: .accent, index: 0
            ) {
                CorePreviewSplit {
                    VStack(spacing: Space.s1) {
                        ForEach(LockWhen.allCases, id: \.self) { option in
                            RadioRow(option.title, subtitle: option.detail, selected: when == option) { when = option }
                        }
                    }
                } preview: {
                    LockTimelinePreview(when: when)
                }
            }
            GlassSection("Unlock", sub: "How you open Ainkrad again", symbol: "touchid", hue: .accent, index: 1) {
                CorePreviewSplit {
                    SwitchLine(title: "Use Touch ID", sub: "Your Mac password always works too", isOn: $touchID)
                } preview: {
                    TouchPreview(touchID: touchID)
                }
            }
            .settingsCard("unlock")
        }
    }
}

extension LockWhen {
    var title: String {
        switch self {
        case .macLocks: "When my Mac locks or sleeps"
        case .alsoAway: "Also after 15 minutes away"
        case .never: "Never"
        }
    }

    var detail: String {
        switch self {
        case .macLocks: "And each time Ainkrad opens."
        case .alsoAway: "When you come back to Ainkrad after 15 minutes in another app."
        case .never: "Anyone at this Mac can open Ainkrad."
        }
    }
}
