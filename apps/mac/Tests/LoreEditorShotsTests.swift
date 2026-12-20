import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import Testing

@testable import AinkradMac

/// Pictures of every editor scene of the mockup's "Editor · Notion-style" group (slash menu, handles, toolbar, colour,
/// each block, the empty note, the top bar's panels, History's diff), on the real Lore screen at 1400, 900 and 640,
/// night and day, in a window off the screen, written as PNGs to the `AINKRAD_SHOTS` folder. Without it the test is
/// skipped: it checks nothing a person doesn't look at.
@MainActor
struct LoreEditorShotsTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]
    /// Only the scenes whose names start with one of these (`AINKRAD_SHOTS_ONLY=00,07`), to look again at some.
    nonisolated static let only = ProcessInfo.processInfo.environment["AINKRAD_SHOTS_ONLY"]?.split(separator: ",")

    nonisolated static func wanted(_ name: String) -> Bool { only?.contains { name.hasPrefix($0) } ?? true }

    /// What each scene does on the page before its picture: the page's own events, as a person's would be.
    static let prelude = """
        const E = window.lore.editor
        const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
        const at = (t) => { let p = -1; E.state.doc.descendants((n, q) => { if (p < 0 && n.isText && n.text.includes(t)) p = q + n.text.indexOf(t) }); return p }
        const box = (s) => document.querySelector(s).getBoundingClientRect()
        const move = (x, y) => document.dispatchEvent(new MouseEvent('mousemove', { clientX: x, clientY: y, bubbles: true }))
        const down = (el, x = 1, y = 1) => el.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, clientX: x, clientY: y }))
        const up = (x = 1, y = 1) => document.dispatchEvent(new MouseEvent('mouseup', { bubbles: true, clientX: x, clientY: y }))
        const key = (k) => E.view.dom.dispatchEvent(new KeyboardEvent('keydown', { key: k, bubbles: true }))
        const hover = (text) => { const r = E.view.coordsAtPos(at(text)); move(r.left + 4, r.top + 4) }
        const scrollTo = (s) => window.scrollTo(0, box(s).top + window.scrollY - 60)
        const newLine = (text) => E.chain().focus().setTextSelection(at('first.') + 6).splitBlock().insertContent(text).run()
        const select = (text) => E.chain().focus().setTextSelection({ from: at(text), to: at(text) + text.length }).run()
        """

    /// Scenes: the file name, what the model does first, and the page's script.
    static let scenes: [(String, (LoreModel) -> Void, String)] = [
        ("00-every-block", { _ in }, ""),
        ("01-scrolled", { _ in }, "scrollTo('.cbk')"),
        ("02-hover-a-block", { _ in }, "hover('Agree the dates')"),
        (
            "03-block-menu", { _ in },
            "hover('Agree the dates'); await sleep(30); down(document.querySelectorAll('.gut .bh')[1]); up()"
        ),
        (
            "04-block-menu-turn-into", { _ in },
            """
            hover('Agree the dates'); await sleep(30); down(document.querySelectorAll('.gut .bh')[1]); up(); await sleep(30)
            document.querySelector('.blockmenu .mi').dispatchEvent(new MouseEvent('mouseenter'))
            """
        ),
        (
            "05-dragging-the-drop-line", { _ in },
            """
            hover('Pick the scope'); await sleep(30)
            const g = document.querySelectorAll('.gut .bh')[1].getBoundingClientRect()
            down(document.querySelectorAll('.gut .bh')[1], g.left, g.top)
            const t = E.view.coordsAtPos(at('Book the load'))
            move(t.left + 40, t.bottom + 2)
            """
        ),
        ("06-slash-menu", { _ in }, "newLine('/')"),
        ("07-slash-filtered", { _ in }, "newLine('/to'); await sleep(30); key('ArrowDown')"),
        ("08-selection-toolbar", { _ in }, "select('the platform crew')"),
        (
            "09-toolbar-link", { _ in },
            """
            select('the platform crew'); await sleep(30); document.querySelector('.seltb [data-t=link]').click(); await sleep(30)
            const i = document.querySelector('.tbpop input'); i.value = 'roll'; i.dispatchEvent(new Event('input'))
            """
        ),
        (
            "10-toolbar-colour", { _ in },
            "select('the platform crew'); await sleep(30); document.querySelector('.seltb [data-t=color]').click()"
        ),
        (
            "11-toolbar-turn-into", { _ in },
            "select('the platform crew'); await sleep(30); document.querySelector('.seltb [data-t=turn]').click()"
        ),
        ("12-toggle-quote-callout", { _ in }, "down(document.querySelector('.tgl')); scrollTo('.tg')"),
        ("13-callout-icon", { _ in }, "scrollTo('.tg'); await sleep(30); down(document.querySelector('.calic'))"),
        ("14-code-language", { _ in }, "scrollTo('.cal'); await sleep(30); down(document.querySelector('.lng'))"),
        (
            "15-table-add-row-column", { _ in },
            "scrollTo('.cbk'); await sleep(30); const t = box('.tableWrapper td'); move(t.left + 10, t.top + 10)"
        ),
        (
            "16-image-drop-zone", { _ in },
            """
            let end = 0; E.state.doc.forEach((n, p) => { if (n.type.name === 'table') end = p + n.nodeSize })
            E.chain().insertContentAt(end, { type: 'imageBlock' }).run(); await sleep(30); scrollTo('.drop')
            """
        ),
        ("17-note-link-picker", { _ in }, "newLine('If the load test fails, follow [[har')"),
        (
            "18-empty-note", { _ in },
            "window.lore.receive(JSON.stringify({ type: 'setDocument', noteId: 'empty', markdown: '', version: 0 })); window.lore.receive(JSON.stringify({ type: 'focus' }))"
        ),
        ("19-top-bar-outline", { $0.toggle(.outline) }, ""),
        ("20-top-bar-linked", { $0.toggle(.linked) }, ""),
        ("21-top-bar-history", { $0.toggle(.history) }, ""),
    ]

    private func settle(_ ms: Int = 150) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private func picture(_ model: LoreModel, _ name: String, width: CGFloat, night: Bool) async throws {
        // A fresh page for each scene: the last scene's edits and pop-ups go before the note comes back.
        NoteEditorHost.shared.enqueue([.setDocument(noteID: "reset", markdown: "")])
        _ = try? await NoteEditorHost.shared.webView.callAsyncJavaScript(
            "document.dispatchEvent(new MouseEvent('mouseup')); document.querySelectorAll('#pops .popg:not(.seltb)').forEach((e) => e.remove())",
            arguments: [:], in: nil,
            contentWorld: .page)
        let height: CGFloat = width == 640 ? 820 : 876
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            LoreScreen().environment(model).padding(Space.s4)
        }
        .environment(ShellModel(defaults: Scratch().defaults))
        .coreTheme()
        .frame(width: width, height: height)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.contentView = nil
            window.close()
        }
        let page = NoteEditorHost.shared
        await WindowShot.stillPage(page)
        try await Task.sleep(for: .milliseconds(700))
        if let scene = Self.scenes.first(where: { $0.0 == name }), !scene.2.isEmpty {
            _ = try await page.webView.callAsyncJavaScript(
                // The page settles first: moving the web view into this window blurs it once.
                Self.prelude + "\nawait sleep(150)\n" + scene.2, arguments: [:], in: nil, contentWorld: .page)
        }
        try await Task.sleep(for: .milliseconds(400))
        let png = try #require(try await WindowShot.png(host))
        let folder = try #require(Self.folder)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try png.write(
            to: URL(fileURLWithPath: folder).appending(path: "ed-\(name)-\(Int(width))-\(night ? "night" : "day").png"))
    }

    @Test(.enabled(if: folder != nil)) func everyEditorSceneAtEachWidth() async throws {
        for night in [true, false] {
            for width: CGFloat in [1400, 900, 640] {
                for (name, setup, _) in Self.scenes where Self.wanted(name) {
                    let model = LoreModel(source: PreviewLoreSource(), defaults: Scratch().defaults, pending: .memory)
                    model.open("kick")
                    await settle()
                    setup(model)
                    await settle()
                    try await picture(model, name, width: width, night: night)
                }
                // History's diff: a version of the Release checklist, its changes on green and red wells.
                guard Self.wanted("22-history-diff") else { continue }
                let model = LoreModel(source: PreviewLoreSource(), defaults: Scratch().defaults, pending: .memory)
                model.open("rel")
                await settle()
                model.toggle(.history)
                await settle()
                model.pickVersion(13)
                await settle(300)
                try await picture(model, "22-history-diff", width: width, night: night)
            }
        }
    }
}
