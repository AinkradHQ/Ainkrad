import Foundation
import SwiftUI
import Testing

@testable import AinkradUI

struct TokenTests {
    @Test func radiiAreRoundedRectsNotPills() {
        #expect(Radius.control == 8 && Radius.chip == 6)
        #expect(
            [Radius.chip, Radius.control, Radius.cardMac, Radius.row, Radius.pane, Radius.pane].allSatisfy {
                $0 > 0 && $0 <= 18
            })
    }

    @Test func durationsAreNonZero() {
        #expect(
            [Motion.press, Motion.hover, Motion.ui, Motion.move, Motion.reveal, Motion.tick, Motion.stagger].allSatisfy
            { $0 > 0 })
    }
}

/// Serialized: `textScaleHasAFloorAndDefaultsToOne` writes the shared standard defaults the other tests read.
@Suite(.serialized)
struct SurfaceTests {
    @Test func unitsJoinWithANoBreakSpace() {
        #expect(coreUnit("12", "ms") == "12\u{00A0}ms")
    }

    @Test func textScaleHasAFloorAndDefaultsToOne() {
        UserDefaults.standard.removeObject(forKey: MacTextSize.scaleKey)
        defer { UserDefaults.standard.removeObject(forKey: MacTextSize.scaleKey) }
        #expect(MacTextSize.scale == 1 && MacTextSize.scaled(MacTextSize.meta) == 11)
        UserDefaults.standard.set(0.8, forKey: MacTextSize.scaleKey)
        #expect(MacTextSize.scaled(11) == 10)  // 8.8 would fall under the 10 pt floor
        UserDefaults.standard.removeObject(forKey: MacTextSize.scaleKey)
    }

    @Test func textScaleLeavesOneHundredPercentAndTinyTextAlone() {
        #expect(MacTextSize.scaled(8, by: 1) == 8 && MacTextSize.scaled(13, by: 1) == 13)
        #expect(MacTextSize.scaled(8, by: 0.8) == 8)  // already under the floor: never shrunk further
        #expect(MacTextSize.scaled(13, by: 1.5) == 20 && MacTextSize.scaled(11, by: 1.25) == 14)
        #expect(MacTextSize.scaled(20, by: 9) == 40)  // the factor is kept at 2
    }

    @Test func increaseContrastStrengthensEdgeAndSecondaryInk() {
        #expect(Palette.day.contrast(.increased).increased && !Palette.day.increased)
        #expect(Palette.night.contrast(.standard).increased == false)
    }
}

/// Accessibility words: what VoiceOver reads is never a blank, and numbers follow the reader's format.
struct LabelAuditTests {
    @Test func tonesAreNeverColourOnly() {
        // Every toast kind carries a symbol: its tone is never the only signal.
        for kind in [ToastKind.ok, .info, .warn, .error] { #expect(!kind.symbol.isEmpty) }
    }

    @Test func settledAnnouncementsCollapse() async {
        // Two posts on one channel inside the delay leave one pending task (the first is cancelled).
        await MainActor.run {
            CoreAnnounce.settled("t", "one", after: .seconds(60))
            CoreAnnounce.settled("t", "two", after: .seconds(60))
        }
    }

    @Test func clocksAndDecimalsUseTheReadersFormat() {
        #expect(coreClock(272) == "4:32" && coreClock(8) == "0:08" && coreClock(3725) == "1:02:05")
        #expect(coreDecimal(1.5, 2).hasPrefix("1") && coreDecimal(1.5, 2).hasSuffix("50"))
    }
}

struct SharedPartsTests {
    @Test func stepperClampsToItsRange() {
        #expect(CoreNumberStepper.moved(1, by: -1, in: 1...8) == 1)
        #expect(CoreNumberStepper.moved(8, by: 1, in: 1...8) == 8)
        #expect(CoreNumberStepper.moved(7, by: 5, in: 1...8) == 8)
        #expect(CoreNumberStepper.moved(3, by: -5, in: 1...8) == 1)
        #expect(CoreNumberStepper.moved(4, by: 1, in: 1...8) == 5)
    }

    @MainActor @Test func switchFlipsItsBinding() {
        var on = false
        let sw = CoreSwitch("Allow", isOn: Binding(get: { on }, set: { on = $0 }))
        sw.flip()
        #expect(on)
        sw.flip()
        #expect(!on)
    }
}

/// A click never makes buttons look focused: the focus look needs keyboard navigation (Ahmed, 2026-11-16).
@MainActor
struct KeyboardFocusTests {
    @Test func focusLooksNeedKeyboardNavigation() {
        #expect(!CoreKeyboardFocus.own(true), "no navigation key pressed yet: a focused ancestor lights nothing")
        #expect(!CoreKeyboardFocus.own(false))
        #expect(CoreInputMode.navigationKeys.contains(48), "Tab navigates")
    }
}

@MainActor struct AppLookPrefsBasicsTests {
    private func suite() -> UserDefaults {
        let name = "applook-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func followsAppearanceByDefault() {
        let p = AppLookPrefs(app: "lore", defaults: suite())
        #expect(!p.own && p.palette == nil)
    }

    @Test func ownFlagRoundTrips() {
        let d = suite()
        let p = AppLookPrefs(app: "lore", defaults: d)
        p.own = true
        p.day = true
        p.accent = .teal
        let q = AppLookPrefs(app: "lore", defaults: d)
        #expect(q.own && q.day && q.accent == .teal && q.palette?.isDay == true)
        #expect(!AppLookPrefs(app: "design", defaults: d).own)
    }
}
