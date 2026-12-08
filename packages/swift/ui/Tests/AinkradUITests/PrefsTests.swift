import Foundation
import Testing

@testable import AinkradUI

/// The settings read what they wrote, one key per value, and fall back to the defaults.
@MainActor
struct PrefsTests {
    @Test func settingsRoundTripAndDefault() throws {
        try withScratchDefaults { d in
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
    }

    @Test func textScaleDefaultsToOneAndReadsLaunchArguments() throws {
        try withScratchDefaults { d in
            #expect(TextSizePrefs(defaults: d).scale == 1)
            TextSizePrefs(defaults: d).scale = 0.8
            #expect(TextSizePrefs(defaults: d).scale == 0.8)
            d.set("1.5", forKey: "core.textScale")  // a launch argument arrives as text
            #expect(TextSizePrefs(defaults: d).scale == 1.5)
        }
    }
}
