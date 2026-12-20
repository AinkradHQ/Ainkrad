import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Pictures of every main Lore scene at 1400, 900 and 640, night and day, on the wallpaper, in a real window off the
/// screen, written as PNGs to the `AINKRAD_SHOTS` folder. Without it the test is skipped: it checks nothing a person
/// doesn't look at.
@MainActor
struct LoreScreenShotsTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]

    private func model() async -> LoreModel {
        let model = LoreModel(source: PreviewLoreSource(), defaults: Scratch().defaults, pending: .memory)
        model.openToday()
        await settle()
        return model
    }

    private func settle(_ ms: Int = 120) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private func draw(_ view: some View, _ name: String, width: CGFloat, night: Bool, height: CGFloat = 820)
        async throws
    {
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            view.padding(Space.s4)
        }
        .environment(ShellModel(defaults: Scratch().defaults))
        .coreTheme()
        .frame(width: width, height: height)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        // Closed by the test, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            // The view goes with the window, so a closed window never redraws while the next scene is set up.
            window.contentView = nil
            window.close()
        }
        await WindowShot.stillPage(.shared)
        try await Task.sleep(for: .milliseconds(900))
        let png = try #require(try await WindowShot.png(host))
        if let folder = Self.folder {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let url = URL(fileURLWithPath: folder).appending(
                path: "lore-\(name)-\(Int(width))-\(night ? "night" : "day").png")
            try png.write(to: url)
        }
    }

    private func screen(_ model: LoreModel) -> some View { LoreScreen().environment(model) }

    @Test(.enabled(if: folder != nil)) func everyMainSceneAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [1400, 900, 640] {
                let m = await model()
                m.open("rel")
                await settle()
                try await draw(screen(m), "01-page", width: width, night: night)
                m.toggleDrawer()
                try await draw(screen(m), "17-drawer", width: width, night: night)
                m.togglePin()
                try await draw(screen(m), "18-drawer-pinned", width: width, night: night)
                m.togglePin()
                m.toggle(.linked)
                await settle()
                try await draw(screen(m), "38-linked", width: width, night: night)
                m.toggle(.history)
                await settle()
                m.pickVersion(13)
                await settle()
                try await draw(screen(m), "40-history-diff", width: width, night: night)
                m.closeSlide()
                m.openPalette()
                m.searchPalette("rollback")
                await settle(300)
                try await draw(screen(m), "35-palette-rollback", width: width, night: night)
                m.paletteQuery = nil
                m.showAll(.all)
                try await draw(screen(m), "28-all-notes", width: width, night: night)
                m.showTrash()
                try await draw(screen(m), "44-trash", width: width, night: night)
            }
        }
    }

    @Test(.enabled(if: folder != nil)) func theSettingsPage() async throws {
        for night in [true, false] {
            let m = await model()
            await m.loadAIAccess()
            try await draw(
                ScrollView { LoreSettings().environment(m) }, "50-settings", width: 900, night: night, height: 1000)
        }
    }

    /// Lore on the made-up notes through the scripted source: save states come from real (scripted) saves.
    private func scripted() async -> (LoreModel, FakeLoreSource) {
        let source = FakeLoreSource()
        let model = LoreModel(source: source, defaults: Scratch().defaults, pending: .memory)
        model.saver.settle = .milliseconds(10)
        model.saver.retryEvery = .seconds(600)
        model.openToday()
        await settle()
        return (model, source)
    }

    /// One edit of the open note, saved now, answered by `step`.
    private func save(_ m: LoreModel, _ source: FakeLoreSource, _ step: FakeLoreSource.Step, edit: String? = nil) {
        source.saves = [step]
        m.edit(edit ?? m.text + " ")
        m.flush()
    }

    @Test(.enabled(if: folder != nil)) func theOtherScenesAt1400() async throws {
        for night in [true, false] {
            let (m, source) = await scripted()
            m.firstRun = true
            try await draw(screen(m), "16-today", width: 1400, night: night)
            m.open("rel")
            await settle()
            m.toggle(.outline)
            try await draw(screen(m), "37-outline", width: 1400, night: night)
            m.closeSlide()
            let rel = try await source.note("rel")
            let merge = SaveOutcome.Merge(device: "air-mac", at: .now, lines: 2, heading: "What is new", version: 13)
            save(m, source, .answer(.merged(rel, merge)))
            await until { m.merged != nil }
            try await draw(screen(m), "42-merged", width: 1400, night: night)
            m.dismissMerged()
            save(m, source, .fail(.unexpected(status: 500)))
            await until { m.save == .failed }
            try await draw(screen(m), "12-couldnt-save", width: 1400, night: night)
            source.saves = [.fail(.unreachable)]
            m.retry()
            await until { m.save == .offline }
            try await draw(screen(m), "11-offline", width: 1400, night: night)
            source.saves = []
            m.retry()
            await until { m.save == .saved }
            m.openPalette()
            try await draw(screen(m), "34-palette-empty", width: 1400, night: night)
            m.searchPalette("zebra")
            await settle(300)
            try await draw(screen(m), "36-palette-nothing", width: 1400, night: night)
            m.paletteQuery = nil
            // A note in no folder: its own shelf and drawer group (audit L-2).
            m.newNote(in: LoreModel.topLevel, title: "Packing list")
            await settle()
            m.showAll(.all)
            try await draw(screen(m), "28b-all-notes-unfiled", width: 1400, night: night, height: 1100)
            m.openFolders.insert(LoreModel.unfiledID)
            m.drawerShown = true
            try await draw(screen(m), "17b-drawer-unfiled", width: 1400, night: night)
            m.drawerShown = false
            m.showAll(.today)
            try await draw(screen(m), "29b-all-today", width: 1400, night: night)
            m.showAll(.folder("harbor"))
            try await draw(screen(m), "29-all-harbor", width: 1400, night: night)
            m.showAll(.folder("travel"))
            try await draw(screen(m), "32-all-empty-folder", width: 1400, night: night)
            m.showAll(.all)
            m.searchShelf("zebra")
            await settle(300)
            try await draw(screen(m), "31-all-no-results", width: 1400, night: night)
            m.searchShelf("")
            m.drawerShown = true
            m.openFolders.insert("travel")
            m.showTrash()
            m.drawerShown = true
            try await draw(screen(m), "27-drawer-empty-folder", width: 1400, night: night)
            m.emptyTrash()
            await settle()
            m.drawerShown = false
            try await draw(screen(m), "47-trash-empty", width: 1400, night: night)
            // The sheets, on their own (a window's sheet isn't in its view).
            m.open("rel")
            await until { m.currentID == "rel" }
            let original = m.text
            let line = "- [ ] Tell the ops channel the window"
            let theirs = original.replacingOccurrences(
                of: line, with: "- [x] Tell the ops channel the window (done, Mira)")
            save(
                m, source, .answer(.conflict(Overlap(theirs: theirs, version: 15, device: "air-mac", at: .now))),
                edit: original.replacingOccurrences(of: line, with: "- [ ] Tell #harbor-ops the window by Friday noon"))
            await until { m.conflict != nil }
            for (sheet, name) in [
                (LoreModel.Sheet.conflict, "43-conflict"), (.shortcuts, "52-shortcuts"),
                (.restoreVersion(13), "41-restore"),
                (.emptyTrash, "46-empty-trash"),
            ] {
                try await draw(
                    LoreSheetView(sheet: sheet).environment(m).frame(maxWidth: .infinity, maxHeight: .infinity), name,
                    width: 900, night: night, height: 560)
            }
            try await draw(
                ScrollView { LoreSettings().environment(m).padding(Space.s6) }.coreIsland(), "51-settings", width: 900,
                night: night)
            // A Core older than Lore: one state with Retry.
            let old = FakeLoreSource()
            old.todayFails = .unexpected(status: 404)
            let lacking = LoreModel(source: old, defaults: Scratch().defaults, pending: .memory)
            lacking.start()
            await until { lacking.coreLacksLore }
            try await draw(screen(lacking), "60-core-without-lore", width: 1400, night: night)
            // Core can't be reached when Lore opens: the offline state, never a lone top bar (audit 2, L-2).
            let away = FakeLoreSource()
            away.todayFails = .unreachable
            let offline = LoreModel(source: away, defaults: Scratch().defaults, pending: .memory)
            offline.start()
            await until { offline.todayFailed }
            try await draw(screen(offline), "61-core-unreachable", width: 1400, night: night)
        }
    }
}
