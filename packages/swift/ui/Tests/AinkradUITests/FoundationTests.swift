import SwiftUI
import Testing

@testable import AinkradUI

struct FoundationTests {
    /// A project's picture follows its slot, never its id: New Project's preview (made before the id exists) matches.
    @Test func projectArtFollowsTheSlot() {
        #expect(ProjectIdentity(id: "draft name", slot: 3) == ProjectIdentity(id: "prj_01", slot: 3))
        #expect(ProjectIdentity(id: "prj_01", slot: 3) != ProjectIdentity(id: "prj_01", slot: 4))
        #expect(ProjectIdentity(id: "ledger") == ProjectIdentity(id: "ledger"))
    }

    /// A radius under half the height it rounds keeps a control a rounded rectangle, never a pill.
    @Test(arguments: [
        (Radius.chip, MacSize.chip), (Radius.chip, MacSize.controlSm), (Radius.control, MacSize.controlMd),
        (Radius.row, MacSize.controlLg + Space.s2),
    ])
    func controlRadiiNeverMakePills(radius: CGFloat, height: CGFloat) {
        #expect(radius * 2 < height)
    }

    @Test(arguments: [Palette.night, Palette.day])
    func increaseContrastTurnsSecondaryInkPrimary(palette: Palette) {
        #expect(!palette.increased && palette.text2 != palette.text)
        let strong = palette.contrast(.increased)
        #expect(strong.increased && strong.text2 == strong.text)
        #expect(!palette.contrast(.standard).increased)
    }

    @Test func themesFollowTheColourScheme() {
        #expect(CoreTheme(.dark) == .night && CoreTheme(.light) == .day)
        #expect(Palette.day.colorScheme == .light && Palette.night.colorScheme == .dark)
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

    @Test(arguments: [
        (CGFloat(8), 1.0, CGFloat(8)), (13, 1, 13),  // 100 %: untouched
        (8, 0.8, 8),  // already under the floor: never shrunk further
        (11, 0.8, 10),  // 8.8 would fall under the 10 pt floor
        (13, 1.5, 20), (11, 1.25, 14),
        (20, 9, 40),  // the factor is kept at 2
    ])
    func textScaleKeepsItsFloorAndRange(size: CGFloat, factor: Double, scaled: CGFloat) {
        #expect(MacTextSize.scaled(size, by: factor) == scaled)
    }

    @Test func unitsJoinWithANoBreakSpace() {
        #expect(CoreFormat.unit("12", "ms") == "12\u{00A0}ms")
    }

    @Test(arguments: [(272, "4:32"), (8, "0:08"), (3725, "1:02:05"), (-5, "0:00")])
    func clocksReadAsMinutesAndHours(seconds: Int, text: String) {
        #expect(CoreFormat.clock(seconds) == text)
    }
}
