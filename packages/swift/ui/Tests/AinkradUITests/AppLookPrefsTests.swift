import Foundation
import SwiftUI
import Testing

@testable import AinkradUI

@MainActor
struct AppLookPrefsTests {
    private func suite() -> UserDefaults {
        let name = "applook-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func ownLookStartsAtAppearance() {
        let p = AppLookPrefs(app: "terminal", defaults: suite())
        #expect(!p.own && p.mode == LookPrefs.shared.mode && p.opacity == LookPrefs.shared.opacity)
        #expect(p.blur == LookPrefs.shared.blur)
    }

    @Test func ownAccentOnlyWhileOwn() {
        let p = AppLookPrefs(app: "lore", defaults: suite())
        p.accent = .rose
        #expect(p.ownAccent == nil)
        p.own = true
        #expect(p.ownAccent == .rose)
    }

    @Test func accentResolvesToThePanesOwnElseGlobal() {
        #expect(GlassInk.accent(.teal) == CoreAccent.teal.fill)
        #expect(GlassInk.accentInk(.teal) == CoreAccent.teal.ink)
        #expect(GlassInk.accent(nil) == AccentPrefs.shared.accent.fill)
        var palette = Palette.night
        palette.accent = .rose
        #expect(palette.btnPrimary == CoreAccent.rose.fill && palette.primary == CoreAccent.rose.ink)
        palette.accent = nil
        #expect(palette.btnPrimary == AccentPrefs.shared.accent.fill)
    }
}
