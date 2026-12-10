import AinkradUI
import SwiftUI

/// Lock: when Ainkrad asks for Touch ID or the Mac password before it shows anything.
struct LockSettings: View {
    @AppStorage(LockWhen.key) private var when = LockWhen.macLocks

    var body: some View {
        GlassSection(
            "Lock Ainkrad",
            sub: "Touch ID or your Mac password opens it. Your AI Sessions keep running while it's locked.",
            symbol: "lock", hue: .accent
        ) {
            VStack(spacing: Space.s1) {
                ForEach(LockWhen.allCases, id: \.self) { option in
                    RadioRow(option.title, subtitle: option.detail, selected: when == option) { when = option }
                }
            }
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
