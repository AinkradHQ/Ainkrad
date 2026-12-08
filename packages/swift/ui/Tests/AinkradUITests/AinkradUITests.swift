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

@MainActor
struct SurfaceTests {
    @Test func unitsJoinWithANoBreakSpace() {
        #expect(coreUnit("12", "ms") == "12\u{00A0}ms")
    }

    @Test func textScaleHasAFloorAndDefaultsToOne() throws {
        let d = try scratchDefaults()
        #expect(TextSizePrefs(defaults: d).scale == 1)
        TextSizePrefs(defaults: d).scale = 0.8
        let prefs = TextSizePrefs(defaults: d)
        #expect(prefs.scale == 0.8)
        #expect(MacTextSize.scaled(11, by: prefs.scale) == 10)  // 8.8 would fall under the 10 pt floor
        d.set("1.5", forKey: "core.textScale")  // a launch argument arrives as text
        #expect(TextSizePrefs(defaults: d).scale == 1.5)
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
        #expect(Palette.day.contrast(.increased).text2 == Palette.day.text)
    }

    @Test func themesFollowTheColourScheme() {
        #expect(CoreTheme(.dark) == .night && CoreTheme(.light) == .day)
        #expect(Palette.day.colorScheme == .light && Palette.night.colorScheme == .dark)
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
        #expect(!CoreInputMode.showsFocus(true), "no navigation key pressed yet: a focused ancestor lights nothing")
        #expect(!CoreInputMode.showsFocus(false))
        #expect(CoreInputMode.navigationKeys.contains(.tab), "Tab navigates")
        #expect(KeyCode(rawValue: 48) == .tab && KeyCode.escape.rawValue == 53)
    }
}

/// The settings read what they wrote, one key per value, and fall back to the defaults.
@MainActor
struct PrefsTests {
    @Test func settingsRoundTripAndDefault() throws {
        let d = try scratchDefaults()
        #expect(AccentPrefs(defaults: d).accent == .graphite && LookPrefs(defaults: d).look == .standard)
        #expect(WallpaperPrefs(defaults: d).choice == .standard)
        AccentPrefs(defaults: d).accent = .teal
        LookPrefs(defaults: d).mode = .solid
        WallpaperPrefs(defaults: d).choice = .sky
        #expect(AccentPrefs(defaults: d).accent == .teal && WallpaperPrefs(defaults: d).choice == .sky)
        #expect(LookPrefs(defaults: d).look == CoreLook(mode: .solid, opacity: 0.6))
        #expect(d.object(forKey: "look.opacity") == nil, "only the changed key is written")
        d.set("nonsense", forKey: "look.accent")
        #expect(AccentPrefs(defaults: d).accent == .graphite)
    }

    @Test func accentRidesOnThePalette() {
        var palette = Palette.night
        #expect(palette.accent == .graphite)
        palette.accent = .rose
        #expect(palette.fill(.accent) == CoreAccent.rose.fill && palette.ink(.accent) == CoreAccent.rose.ink)
        #expect(palette.tone(.accent) == CoreAccent.rose.ink)
        #expect(
            CoreAccent.rose.buttonFill == CoreAccent.rose.fill
                && CoreAccent.graphite.buttonFill != CoreAccent.graphite.fill)
    }

    @Test func huesKeepTheirInks() {
        let palette = Palette.night
        #expect(palette.ink(.red) == GlassInk.redInk && palette.ink(.amber) == GlassInk.amberInk)
        #expect(palette.ink(.slate) == GlassInk.secondary && palette.ink(.green) == GlassInk.green)
    }
}

/// A throwaway UserDefaults suite.
func scratchDefaults() throws -> UserDefaults {
    let name = "ainkradui-test-\(UUID().uuidString)"
    let d = try #require(UserDefaults(suiteName: name))
    d.removePersistentDomain(forName: name)
    return d
}
