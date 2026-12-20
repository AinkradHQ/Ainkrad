import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// The Lore audit's Mac rows (2026-12-19): every note has a home and the counts add up, the top bar follows a live
/// resize, template notes are named, Daily holds day notes only, the picker sees every note, Create keeps the page,
/// the hint shows once, templates sort by name, links read as the page does, a folder rename can be undone, and the
/// today template is kept by id.
@MainActor
struct LoreAuditFixTests {
    /// Lets a window draw (an animation-free wait for its layout to settle; only the render tests use it).
    private func draw(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private func model(_ source: FakeLoreSource = FakeLoreSource(), defaults: UserDefaults = Scratch().defaults)
        async -> LoreModel
    {
        let model = LoreModel(source: source, defaults: defaults, pending: .memory)
        model.start()
        await until { model.currentID != nil }
        return model
    }

    /// L-2.
    @Test func notesInNoFolderHaveAHomeAndTheCountsAddUp() async {
        let source = FakeLoreSource()
        let model = await model(source)
        model.newNote(in: LoreModel.topLevel, title: "Loose idea")
        await until { !model.unfiled.isEmpty }
        #expect(model.unfiled.map(\.title) == ["Loose idea"])
        #expect(source.all.first { $0.title == "Loose idea" }?.folderID == nil)
        let folders = model.folders.filter { !$0.isTemplates }.map { model.notes(in: $0.id).count }.reduce(0, +)
        #expect(model.writing.count == folders + model.unfiled.count)
    }

    /// L-3: the page's width comes from the window's, less a pinned drawer.
    @Test func thePageWidthFollowsTheWindow() {
        #expect(LoreLayout.pageWidth(556, pinned: false, width: .narrow) == 556)
        #expect(LoreLayout.pageWidth(1400, pinned: true, width: .wide) == 1400 - LoreLayout.drawer - Space.s3)
        #expect(LoreLayout.pageWidth(900, pinned: true, width: .medium) == 900 - LoreLayout.drawerMedium - Space.s3)
    }

    /// Lore on the page `rel`, in a window `width` wide, off the screen.
    private func window(width: CGFloat, model: LoreModel, page: CGFloat? = nil) -> (NSWindow, NSHostingView<some View>)
    {
        let screen = Group {
            if let page { LorePage(width: LoreWidth(page), pageWidth: page) } else { LoreScreen() }
        }
        let root = screen.environment(model).environment(ShellModel(defaults: Scratch().defaults)).coreTheme()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        return (window, host)
    }

    /// The window's top bar (its first 64 pt) as pixels. The hosting view is flipped: the top is at y 0.
    private func topBar(_ host: NSView) throws -> Data {
        let strip = CGRect(x: 0, y: host.isFlipped ? 0 : host.bounds.height - 64, width: host.bounds.width, height: 64)
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: strip))
        host.cacheDisplay(in: strip, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    /// L-3: a window narrowed from 1400 to 556 while open draws the top bar of a 556 pt page (⌘K's field folded to its
    /// icon, New Note inside), not the wide one cut off.
    @Test func aLiveResizeFoldsTheTopBar() async throws {
        let resized = await model()
        resized.open("rel")
        let fresh = await model()
        fresh.open("rel")
        await until { resized.currentID == "rel" && fresh.currentID == "rel" }
        let (big, bigHost) = window(width: 1400, model: resized)
        defer { big.close() }
        await draw(500)
        big.setContentSize(CGSize(width: 556, height: 700))
        await draw(700)
        let (small, smallHost) = window(width: 556, model: fresh, page: 556)
        defer { small.close() }
        await draw(700)
        #expect(bigHost.bounds.width == 556)
        #expect(try topBar(bigHost) == topBar(smallHost))
    }

    /// Move to Notes: a note leaves its folder (dragged onto Notes, or Move to Folder → Notes), with Undo.
    @Test func aNoteMovesOutOfEveryFolderAndBack() async {
        let source = FakeLoreSource()
        let model = await model(source)
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.move("rb", to: nil)
        await until { toast != nil }
        #expect(source.asked.last == "move rb -" && model.unfiled.map(\.id) == ["rb"])
        #expect(toast?.message == "Moved “Rollback runbook” to Notes")
        if case .undo(let undo)? = toast?.action { undo() }
        #expect(await until { source.asked.last == "move rb harbor" })
        #expect(model.unfiled.isEmpty)
    }

    /// L-6.
    @Test func aTemplateNoteIsNamedForTheDayAndTheTemplate() async {
        let source = FakeLoreSource()
        let model = await model(source)
        let day = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        #expect(model.templateTitle("tmeet") == "\(day) Meeting")
        model.newNote(template: "tmeet")
        await until { model.text.hasPrefix("# \(day) Meeting") }
        #expect(source.asked.last == "create \(day) Meeting")
        #expect(model.text.hasPrefix("# \(day) Meeting"))
    }

    /// L-12.
    @Test func dailyTakesDayNotesOnly() async {
        let source = FakeLoreSource()
        let model = await model(source)
        model.newNote(in: "daily", title: "Plain")
        #expect(await until { source.all.contains { $0.title == "Plain" } })
        #expect(source.all.first { $0.title == "Plain" }?.folderID != "daily")
    }

    /// L-13, L-15, L-16.
    @Test func theOverlapsTimeThePickersRowsAndCreateStayingOnThePage() async {
        let source = FakeLoreSource()
        let model = await model(source)
        let before = model.lastEditAt
        await until { Date.now > before.addingTimeInterval(0.01) }
        model.edit(model.text + "x")
        #expect(model.lastEditAt > before)
        let candidates = model.linkNotes
        // Every note, the open one too: a link to itself reads as solid (audit 2, L-17).
        #expect(candidates.count == model.writing.count)
        #expect(candidates.contains { $0.title == model.note(model.currentID)?.title })
        #expect(candidates.contains { $0.title == "Lentil soup" && $0.folder == "Recipes" })
        let page = model.currentID
        model.createLinked("Load test results")
        #expect(await until { source.all.contains { $0.title == "Load test results" } })
        #expect(model.currentID == page && source.all.contains { $0.title == "Load test results" })
    }

    /// L-21.
    @Test func theFirstRunHintShowsOnce() async {
        let defaults = Scratch().defaults
        let first = FakeLoreSource()
        first.all.removeAll { $0.day != nil }
        #expect(await model(first, defaults: defaults).firstRun)
        let again = FakeLoreSource()
        again.all.removeAll { $0.day != nil }
        #expect(await !model(again, defaults: defaults).firstRun)
    }

    /// L-26, L-27.
    @Test func templatesSortByNameAndLinksReadAsThePage() async {
        let model = await model()
        #expect(model.notes(in: "tpl").map(\.title) == ["Checklist", "Daily", "Meeting"])
        let (line, marks) = LoreMarks.unbracketed("See [[Release 2.4]] now", [4..<19])
        #expect(line == "See Release 2.4 now" && marks == [4..<15])
    }

    /// L-32.
    @Test func aFolderRenameCanBeUndone() async {
        let source = FakeLoreSource()
        let model = await model(source)
        var toast: ToastItem?
        model.showToast = { toast = $0 }
        model.renamingFolder = "ideas"
        model.commitFolderName("Someday")
        #expect(await until { toast != nil })
        #expect(model.folder("ideas")?.name == "Someday")
        if case .undo(let undo)? = toast?.action { undo() }
        #expect(await until { model.folder("ideas")?.name == "Ideas" })
    }

    /// L-33.
    @Test func theTodayTemplateIsKeptByIdAndAnOldTitleStillWorks() async {
        let defaults = Scratch().defaults
        let model = await model(defaults: defaults)
        defaults.set("tcheck", forKey: Prefs.loreTodayTemplate.key)
        #expect(model.todayTemplate?.title == "Checklist")
        defaults.set("Meeting", forKey: Prefs.loreTodayTemplate.key)
        #expect(model.todayTemplate?.id == "tmeet")
        // Daily is Core's own (its stored role): `/today` is asked without a template.
        defaults.set("Daily", forKey: Prefs.loreTodayTemplate.key)
        #expect(model.todayTemplate == nil)
        defaults.set("", forKey: Prefs.loreTodayTemplate.key)
        #expect(model.todayTemplate == nil)
    }
}
