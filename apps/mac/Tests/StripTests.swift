import CoreGraphics
import Testing

@testable import AinkradMac

struct StripTests {
    /// Opens `apps` one after another from the desktop.
    private func strip(_ apps: AppWindow...) -> Strip {
        var strip = Strip()
        for app in apps { strip.open(app) }
        return strip
    }

    private func widths(_ strip: Strip) -> [Double] { strip.columns.map { ($0.width * 100).rounded() / 100 } }

    // MARK: Placing

    @Test func startsOnTheDesktopWithNoTabs() {
        let strip = Strip()
        #expect(strip.focused == nil && strip.page == 0 && strip.pageCount == 1 && strip.tabs.isEmpty)
    }

    /// Every launch starts on the desktop; what an earlier build saved of the strip is cleared, not brought back.
    @MainActor @Test func aLaunchOpensNoWindowsAndClearsTheOldSavedStrip() {
        let defaults = Scratch().defaults
        defaults.set(["0.5;false;sessions", "0.5;false;projects"], forKey: "shell.strip")
        defaults.set("projects", forKey: "shell.stripFocus")
        Prefs.migrate(defaults)
        let shell = ShellModel(defaults: defaults)
        #expect(shell.strip.tabs.isEmpty && shell.route == .home)
        #expect(defaults.object(forKey: "shell.strip") == nil && defaults.object(forKey: "shell.stripFocus") == nil)
    }

    /// Focus starts by itself only when this holds.
    @Test func aWindowIsAloneOnlyWithNothingBesideIt() {
        #expect(Strip().isAlone(.terminals))
        #expect(strip(.terminals).isAlone(.terminals))
        #expect(!strip(.sessions, .terminals).isAlone(.terminals))
        #expect(!strip(.sessions).isAlone(.terminals), "it would open beside")
    }

    @Test func theFirstWindowFillsANewScreen() {
        let strip = strip(.sessions)
        #expect(strip.places.map(\.page) == [1] && widths(strip) == [1] && strip.tabs == [.sessions])
    }

    @Test func aSessionOpenedFromAProjectJoinsItsColumnOnAFullScreen() {
        var strip = strip(.machines, .projects)
        strip.open(.sessions, from: .projects)
        #expect(strip.columns.count == 2 && strip.columns[1].apps == [.projects, .sessions])
        #expect(strip.focused == .sessions)
        // A full column: the session swaps in under the project, the other window moves to the next screen.
        var full = self.strip(.machines, .projects)
        full.open(.terminals, from: .projects)
        full.open(.sessions, from: .projects)
        #expect(full.columns.map(\.apps) == [[.machines], [.projects, .sessions], [.terminals]])
        #expect(full.focused == .sessions && full.pageCount == 3)
        var alone = self.strip(.projects)
        alone.open(.sessions, from: .projects)
        #expect(alone.columns.count == 2)
        // Three side by side: a fourth never stacks, even from a project.
        var three = self.strip(.machines, .projects, .terminals)
        three.open(.sessions, from: .projects)
        #expect(three.columns.map(\.apps) == [[.machines], [.projects], [.terminals], [.sessions]])
        #expect(three.places.map(\.page) == [1, 1, 1, 2])
    }

    @Test func aSecondAndThirdWindowSplitTheScreenEvenly() {
        var strip = strip(.sessions, .projects)
        #expect(widths(strip) == [0.5, 0.5] && strip.tabs == [.sessions, .projects])
        strip.open(.machines)
        #expect(widths(strip) == [0.33, 0.33, 0.33] && strip.pageCount == 2 && strip.focused == .machines)
    }

    @Test func aFourthWindowTakesAScreenOfItsOwn() {
        var strip = strip(.sessions, .projects, .machines)
        strip.focus(.projects)
        strip.open(.settings)
        #expect(strip.columns.map(\.apps) == [[.sessions], [.projects], [.machines], [.settings]])
        #expect(strip.places.map(\.page) == [1, 1, 1, 2] && strip.focused == .settings)
    }

    @Test func openingAnOpenAppOnlyFocusesIt() {
        var strip = strip(.sessions, .projects)
        strip.open(.sessions)
        #expect(strip.columns.count == 2 && strip.focused == .sessions)
    }

    @Test func homeShowsTheDesktopAndKeepsTheWindows() {
        var strip = strip(.sessions)
        strip.open(.home)
        #expect(strip.focused == nil && strip.page == 0 && strip.columns.count == 1)
    }

    @Test func fromTheDesktopANewWindowGetsItsOwnScreen() {
        var strip = strip(.sessions)
        strip.open(.home)
        strip.open(.projects)
        #expect(strip.columns.map(\.apps) == [[.projects], [.sessions]] && strip.places.map(\.page) == [1, 2])
    }

    // MARK: Closing

    @Test func closingGivesTheRoomBackAndTheFocusToANeighbour() {
        var strip = strip(.sessions, .projects, .machines)
        strip.close(.machines)
        #expect(widths(strip) == [0.5, 0.5] && strip.focused == .projects)
        strip.close(.sessions)
        #expect(widths(strip) == [1] && strip.focused == .projects)
        strip.close(.projects)
        #expect(strip.focused == nil && strip.columns.isEmpty)
    }

    @Test func closingAStackedWindowLeavesItsPartner() {
        var strip = strip(.sessions, .projects, .machines, .settings)
        strip.stack(.settings, onto: 2)
        strip.close(.settings)
        #expect(strip.columns.map(\.apps) == [[.sessions], [.projects], [.machines]] && strip.focused == .machines)
    }

    @Test func closingAnUnfocusedWindowKeepsTheFocus() {
        var strip = strip(.sessions, .projects)
        strip.close(.sessions)
        #expect(strip.focused == .projects && widths(strip) == [1])
    }

    // MARK: Moving around

    @Test func stepMovesAWholeScreenAndStopsAtTheEnds() {
        var strip = strip(.sessions)
        strip.open(.home)
        strip.step(-1)
        #expect(strip.page == 0)
        strip.step(1)
        #expect(strip.focused == .sessions)
        strip.step(1)
        #expect(strip.focused == .sessions)
    }

    @Test func arrowsWalkTheColumnsAndTheDesktop() {
        var strip = strip(.sessions, .projects)
        strip.focusNext(-1)
        #expect(strip.focused == .sessions)
        strip.focusNext(-1)
        #expect(strip.focused == nil)
        strip.focusNext(-1)
        #expect(strip.focused == nil)
        strip.focusNext(1)
        strip.focusNext(1)
        strip.focusNext(1)
        #expect(strip.focused == .projects)
    }

    @Test func widthStepsThroughThirdsHalvesAndFull() {
        var strip = strip(.sessions, .projects)
        strip.cycleWidth()
        #expect(widths(strip) == [0.33, 0.67] && strip.pageCount == 2)
        // Full width: the other window takes a screen of its own before it.
        strip.cycleWidth()
        #expect(widths(strip) == [1, 1] && strip.places.map(\.page) == [1, 2])
        // Back at the narrowest, it rejoins the screen it left.
        strip.cycleWidth()
        #expect(widths(strip) == [0.67, 0.33] && strip.places.map(\.page) == [1, 1])
        strip.cycleWidth()
        #expect(widths(strip) == [0.5, 0.5] && strip.places.map(\.page) == [1, 1])
    }

    @Test(arguments: [AppWindow.sessions, .projects, .machines])
    func aWholeWidthCycleEndsAsItBegan(_ app: AppWindow) {
        var strip = strip(.sessions, .projects, .machines)
        strip.focus(app)
        let began = strip.columns
        for _ in Strip.widths { strip.cycleWidth() }
        #expect(strip.columns == began && strip.focused == app)
    }

    @Test func theLastWindowGrowingKeepsItsNearestNeighbour() {
        var strip = strip(.sessions, .projects, .machines)
        strip.cycleWidth()
        #expect(widths(strip) == [1, 0.5, 0.5] && strip.places.map(\.page) == [1, 2, 2])
    }

    @Test func aMoveThatPushesAWindowOffSaysSoEvenWhenItLandsAlone() {
        var strip = strip(.sessions, .projects, .machines, .settings)
        let before = strip
        strip.shift(.settings, by: -1)
        #expect(strip.pushed(from: before, acting: .settings, stays: false) == [.machines])
    }

    @Test func aMoveReportsTheWindowsItKnocksOnFromLaterScreens() {
        var strip = strip(.sessions, .projects, .machines, .terminals, .hosts, .lore)
        let before = strip
        strip.move(.terminals, to: 0)
        #expect(strip.pushed(from: before, acting: .terminals, stays: false) == [.machines, .lore])
    }

    @Test func undoKeepsFullScreenOnAWindowThatStaysOnItsScreen() {
        let before = strip(.sessions, .projects, .machines)
        var strip = before
        strip.open(.settings)
        strip.focus(.sessions)
        strip.toggleZoom()
        strip.restore(from: before)
        #expect(strip.zoomed == .sessions && strip.focused == .sessions && !strip.openApps.contains(.settings))
    }

    @Test func aWidthChangeLeavesTheOtherScreensAlone() {
        // Screen 1: sessions at full width. Screen 2: projects and machines at ½ each.
        var strip = strip(.sessions)
        strip.open(.projects)
        strip.moveToNewScreen(.projects)
        strip.open(.machines)
        #expect(strip.places.map(\.page) == [1, 2, 2])
        strip.focus(.sessions)
        strip.cycleWidth()
        #expect(widths(strip) == [0.33, 0.5, 0.5] && strip.places.map(\.page) == [1, 2, 2])
    }

    @Test func windowsThatNoLongerFitMoveOnToAScreenOfTheirOwn() {
        var strip = strip(.sessions, .projects, .machines)
        strip.focus(.projects)
        strip.cycleWidth()
        // ½ leaves room for one more third: sessions shares the screen, machines moves on and fills its own.
        #expect(widths(strip) == [0.5, 0.5, 1] && strip.places.map(\.page) == [1, 1, 2])
    }

    @Test func aWiderWindowKeepsAsManyNeighboursAsFit() {
        var strip = strip(.sessions, .projects, .machines)
        strip.focus(.sessions)
        let before = strip
        strip.cycleWidth()
        #expect(widths(strip) == [0.5, 0.5, 1] && strip.places.map(\.page) == [1, 1, 2])
        #expect(strip.pushed(from: before, acting: .sessions, stays: true) == [.machines])
    }

    @Test func takingAWindowOutOfAStackSaysWhichOneItPushedOff() {
        var strip = strip(.sessions, .projects, .machines, .settings)
        strip.stack(.settings, onto: 1)
        let before = strip
        strip.unstack(.settings)
        #expect(strip.pushed(from: before, acting: .settings, stays: false) == [.machines])
    }

    @Test func arrowsReachTheWindowsOfAStack() {
        var strip = strip(.sessions, .projects, .machines)
        strip.focus(.projects)
        strip.open(.settings)
        strip.stack(.settings, onto: 1)
        strip.focus(.projects)
        strip.focusNext(1)
        #expect(strip.focused == .settings)
        strip.focusNext(1)
        #expect(strip.focused == .machines)
    }

    // MARK: Full screen and overview

    @Test func fullScreenTakesTurnsAndEndsWithEsc() {
        var strip = strip(.sessions, .projects)
        strip.toggleZoom()
        #expect(strip.zoomed == .projects)
        strip.focusNext(-1)
        #expect(strip.zoomed == .sessions && strip.focused == .sessions)
        strip.focus(.projects)
        #expect(strip.zoomed == .projects)
        let left = strip.back()
        #expect(left && strip.zoomed == nil)
        let again = strip.back()
        #expect(!again)
    }

    @Test func closingTheFullScreenWindowFillsTheScreenWithTheNext() {
        var strip = strip(.sessions, .projects, .machines)
        strip.focus(.projects)
        strip.toggleZoom()
        strip.close(.projects)
        #expect(strip.zoomed == .machines && strip.focused == .machines)
        strip.close(.machines)
        strip.close(.sessions)
        #expect(strip.zoomed == nil && strip.focused == nil)
    }

    @Test func anythingThatMovesTheStripLeavesFullScreen() {
        var strip = strip(.sessions)
        strip.toggleZoom()
        strip.open(.projects)
        #expect(strip.zoomed == nil)
        strip.toggleZoom()
        strip.toggleOverview()
        #expect(strip.zoomed == nil && strip.overview)
        strip.open(.sessions)
        #expect(!strip.overview)
    }

    // MARK: Dragging

    @Test func movingAWindowGivesItAColumnOfItsOwn() {
        var strip = strip(.sessions, .projects, .machines, .settings)
        strip.move(.settings, to: 0)
        #expect(strip.columns.map(\.apps) == [[.settings], [.sessions], [.projects], [.machines]])
        #expect(strip.focused == .settings)
    }

    @Test func aWindowMovedOutOfAStackSharesItsScreen() {
        var strip = strip(.machines, .settings)
        strip.stack(.settings, onto: 0)
        #expect(strip.columns.map(\.width) == [1])
        strip.move(.settings, to: 1)
        #expect(strip.columns.map(\.apps) == [[.machines], [.settings]])
        #expect(strip.columns.map(\.width) == [0.5, 0.5] && strip.places[0].page == strip.places[1].page)
    }

    @Test func aMovedWindowThatWouldBeTooNarrowKeepsItsWidth() {
        var strip = strip(.sessions, .projects, .machines, .settings)
        strip.stack(.settings, onto: 2)
        strip.move(.settings, to: 3)
        #expect(strip.columns.map(\.apps) == [[.sessions], [.projects], [.machines], [.settings]])
        let third = 1.0 / 3
        #expect(strip.columns.map(\.width) == [third, third, third, third])
    }

    @Test func movingToTheNextScreenJoinsItOrOpensANewOne() {
        var strip = strip(.sessions, .projects)
        strip.moveToScreen(.projects, by: 1)
        #expect(strip.columns.map(\.apps) == [[.sessions], [.projects]])
        #expect(strip.columns.map(\.width) == [1, 1] && strip.places[1].page == 2)
        strip.moveToScreen(.sessions, by: 1)
        #expect(strip.columns.map(\.apps) == [[.projects], [.sessions]] && strip.pageCount == 2)
        #expect(strip.columns.map(\.width) == [0.5, 0.5] && strip.focused == .sessions)
    }

    @Test func movingBeforeTheFirstScreenOpensANewOneThere() {
        var strip = strip(.sessions, .projects)
        strip.moveToScreen(.projects, by: -1)
        #expect(strip.columns.map(\.apps) == [[.projects], [.sessions]])
        #expect(strip.places.map(\.page) == [1, 2])
    }

    @Test func aWindowCanTakeANewScreenAndTheOverviewStaysOpen() {
        var strip = strip(.sessions, .projects, .machines)
        strip.toggleOverview()
        strip.moveToNewScreen(.sessions)
        #expect(strip.columns.map(\.apps) == [[.projects], [.machines], [.sessions]])
        #expect(strip.places.map(\.page) == [1, 1, 2] && strip.overview)
    }

    @Test func stackingPutsAWindowUnderAnother() {
        var strip = strip(.sessions, .projects)
        strip.stack(.projects, onto: 0)
        #expect(strip.columns.map(\.apps) == [[.sessions, .projects]] && strip.focused == .projects)
    }

    @Test func stackingGivesTheEmptiedColumnsRoomBack() {
        var strip = strip(.sessions, .projects, .machines)
        strip.stack(.projects, onto: 0)
        #expect(strip.columns.map(\.width) == [0.5, 0.5])
    }
}

@MainActor
struct StripLayoutTests {
    private let size = CGSize(width: 1440, height: 900)

    private func layout(_ apps: AppWindow...) -> StripLayout {
        var strip = Strip()
        for app in apps { strip.open(app) }
        // The fourth goes under the third, for the tests of a stack.
        if apps.count == 4 { strip.stack(apps[3], onto: 2) }
        return StripLayout(size: size, strip: strip)
    }

    @Test func halvesSitBetweenTheEdgesWithAGap() {
        let frames = layout(.sessions, .projects).columnFrames
        #expect(frames[0].minX == 1440 + 16 && frames[1].maxX == 2 * 1440 - 16)
        #expect(frames[1].minX - frames[0].maxX == 12 && frames[0].width == frames[1].width)
    }

    @Test func stackedWindowsShareTheColumnsHeight() {
        let windows = layout(.sessions, .projects, .machines, .settings).windows
        let top = windows.first { $0.app == .machines }!.frame
        let bottom = windows.first { $0.app == .settings }!.frame
        #expect(top.minX == bottom.minX && bottom.minY - top.maxY == 12 && top.height == bottom.height)
    }

    @Test func aDropOnAWindowsMiddleStacksAndNearItsEdgeMoves() {
        let layout = layout(.sessions, .projects)
        let left = layout.columnFrames[0].offsetBy(dx: -layout.pageOffset, dy: 0)
        let middle = CGPoint(x: left.midX, y: left.midY)
        #expect(layout.target(at: middle, dragging: .projects)?.action == .stack(onto: 0))
        #expect(layout.target(at: CGPoint(x: left.minX + 4, y: 400), dragging: .projects)?.action == .move(to: 0))
        // A window never stacks on itself.
        #expect(layout.target(at: middle, dragging: .sessions)?.action == .move(to: 0))
    }

    @Test func inTheOverviewTheNewScreenTileTakesADrop() {
        var strip = Strip()
        for app: AppWindow in [.sessions, .projects] { strip.open(app) }
        strip.toggleOverview()
        let layout = StripLayout(size: size, strip: strip)
        let tile = layout.viewRect(layout.newScreen)
        #expect(tile.maxX < 1440 && tile.minX > 0)
        let drop = layout.target(at: CGPoint(x: tile.midX, y: tile.midY), dragging: .sessions)
        #expect(drop?.action == .newScreen)
        let back = layout.stripPoint(CGPoint(x: tile.minX, y: tile.minY))
        #expect(abs(back.x - layout.newScreen.minX) < 0.001 && abs(back.y - layout.newScreen.minY) < 0.001)
    }

    @Test func aDropInTheOverviewsMarginLandsOnNoOtherRow() {
        var strip = Strip()
        for app: AppWindow in [.sessions, .projects, .machines] { strip.open(app) }
        strip.toggleOverview()
        let layout = StripLayout(size: size, strip: strip)
        let row = layout.viewRect(layout.desktop).midY
        #expect(layout.target(at: CGPoint(x: 1430, y: row), dragging: .sessions) == nil)
    }

    @Test func theOverviewFillsTheWindowWithEveryScreen() {
        var strip = Strip()
        for app: AppWindow in [.sessions, .projects, .machines] { strip.open(app) }
        strip.toggleOverview()
        let layout = StripLayout(size: size, strip: strip)
        let tiles = (layout.windows.map(\.frame) + [layout.desktop, layout.newScreen]).map(layout.viewRect)
        let all = tiles.dropFirst().reduce(tiles[0]) { $0.union($1) }
        #expect(CGRect(origin: .zero, size: size).contains(all))
        #expect(all.width > size.width * 0.8 && all.height > size.height * 0.8)
    }
}

// MARK: Arranging from the keyboard

@Suite struct StripKeyboardTests {
    private func strip(_ apps: AppWindow...) -> Strip {
        var strip = Strip()
        for app in apps { strip.open(app) }
        return strip
    }

    @Test func aWindowMovesOnePlaceLeftOrRight() {
        var strip = strip(.sessions, .projects)
        strip.shift(.projects, by: -1)
        #expect(strip.columns.map(\.apps) == [[.projects], [.sessions]] && strip.focused == .projects)
        strip.shift(.projects, by: -1)
        #expect(strip.columns.map(\.apps) == [[.projects], [.sessions]])
        strip.shift(.projects, by: 1)
        #expect(strip.columns.map(\.apps) == [[.sessions], [.projects]])
    }

    @Test func aStackedWindowStepsOutOnItsOwnScreen() {
        var strip = strip(.sessions, .projects)
        strip.stackBeside(.projects)
        #expect(strip.columns.map(\.apps) == [[.sessions, .projects]])
        strip.shift(.projects, by: -1)
        #expect(strip.columns.map(\.apps) == [[.projects], [.sessions]])
        #expect(strip.places[0].page == strip.places[1].page)
    }

    @Test func stackingTakesTheWindowBesideAndUnstackingGivesItBack() {
        var strip = strip(.sessions, .projects)
        strip.stackBeside(.sessions)
        #expect(strip.columns.map(\.apps) == [[.projects, .sessions]])
        strip.unstack(.sessions)
        #expect(strip.columns.map(\.apps) == [[.projects], [.sessions]])
        #expect(strip.places[0].page == strip.places[1].page)
        strip.unstack(.sessions)
        #expect(strip.columns.count == 2)
    }

    @Test func aFullStackTakesNoMoreWindows() {
        var strip = strip(.sessions, .projects, .machines)
        strip.stack(.sessions, onto: 1)
        #expect(strip.columns.map(\.apps) == [[.projects, .sessions], [.machines]])
        strip.stack(.machines, onto: 0)
        #expect(strip.columns.map(\.apps) == [[.projects, .sessions], [.machines]])
        #expect(!strip.canStack(.machines, onto: 0) && !strip.canStack(.sessions, onto: 0))
    }

    /// A window runs its loops only on the page in view.
    @Test func onlyTheWindowsOnThePageInViewRunLoops() {
        let page = CGRect(x: 1440, y: 0, width: 720, height: 900)
        #expect(StripView.onPage(page, offset: 1440, width: 1440))
        #expect(!StripView.onPage(page, offset: 0, width: 1440))
        #expect(!StripView.onPage(page, offset: 2880, width: 1440))
        #expect(
            StripView.onPage(CGRect(x: 1000, y: 0, width: 720, height: 900), offset: 1440, width: 1440), "partly in")
    }
}
