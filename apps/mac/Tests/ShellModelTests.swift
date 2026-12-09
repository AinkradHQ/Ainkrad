import Foundation
import Testing

@testable import AinkradMac

@MainActor
struct ShellModelTests {
    private func items(_ n: Int) -> [ShellItem] { (0..<n).map { ShellItem(id: "\($0)", title: "t\($0)", detail: "") } }

    @Test func unknownCountsHideEverything() {
        let shell = ShellModel()
        for route in Route.allCases { #expect(shell.badge(for: route) == nil) }
        #expect(!shell.isRunning)
        #expect(shell.link == .notConnected)
        #expect(shell.subtitle(for: .machines) == "")
    }

    @Test func openQuestionsShowAmberOverRunning() {
        let shell = ShellModel()
        shell.running = items(3)
        shell.asks = items(2)
        #expect(shell.badge(for: .sessions) == NavBadge(text: "2", needsYou: true))
        #expect(shell.isRunning)
    }

    @Test func noQuestionsShowTheRunningCount() {
        let shell = ShellModel()
        shell.running = items(3)
        shell.asks = []
        #expect(shell.badge(for: .sessions) == NavBadge(text: "3", needsYou: false))
        shell.running = []
        #expect(shell.badge(for: .sessions) == nil)
        #expect(!shell.isRunning)
    }

    @Test func projectsAndMachinesBadges() {
        let shell = ShellModel()
        shell.projects = items(6)
        shell.machinesOnline = 2
        #expect(shell.badge(for: .machines) == nil)
        shell.machinesTotal = 3
        #expect(shell.badge(for: .projects) == NavBadge(text: "6", needsYou: false))
        #expect(shell.badge(for: .machines) == NavBadge(text: "2/3", needsYou: false))
        #expect(shell.badge(for: .home) == nil)
    }

    @Test func answeringRemovesTheQuestionAndClosesTheLauncher() {
        let shell = ShellModel()
        shell.asks = items(2)
        shell.launcherOpen = true
        shell.perform(.answer(id: "0", allow: true))
        #expect(shell.asks?.map(\.id) == ["1"])
        #expect(!shell.launcherOpen)
        #expect(shell.toast?.message == "Allowed once")
    }

    @Test func goingSomewhereClosesOverlays() {
        let shell = ShellModel()
        shell.glanceOpen = true
        shell.launcherOpen = true
        #expect(!shell.glanceOpen)
        shell.go(.projects)
        #expect(shell.route == .projects && !shell.launcherOpen)
    }

    @Test func dayPartNamesTheTimeOfDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 9))!
        #expect(ShellModel.dayPart(date, calendar: cal).hasSuffix("morning"))
    }
}

@MainActor
struct CustomWallpaperTests {
    private func temp() -> (UserDefaults, URL) {
        let name = "test.\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appending(path: name)
        return (UserDefaults(suiteName: name)!, folder)
    }

    @Test func missingFileFallsBackToRidge() {
        let (defaults, folder) = temp()
        defaults.set("custom-gone.png", forKey: CustomWallpaper.key)
        let wallpaper = CustomWallpaper(defaults: defaults, folder: folder)
        #expect(wallpaper.image == nil)
        #expect(defaults.string(forKey: CustomWallpaper.key) == nil)
    }

    @Test func unreadableFileIsRefusedAndRidgeStays() throws {
        let (defaults, folder) = temp()
        let junk = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        try Data("not an image".utf8).write(to: junk)
        let wallpaper = CustomWallpaper(defaults: defaults, folder: folder)
        #expect(throws: CustomWallpaper.ChooseError.self) { try wallpaper.choose(junk) }
        #expect(wallpaper.image == nil)
        #expect(defaults.string(forKey: CustomWallpaper.key) == nil)
    }
}
