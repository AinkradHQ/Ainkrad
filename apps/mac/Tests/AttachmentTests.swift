import AinkradKit
import AinkradUI
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

/// Images and files go with a message from either box: picked, dropped or pasted, with or without words.
@MainActor
struct AttachmentTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "attachments-\(UUID().uuidString)")

    /// A file of that name in a scratch folder, removed with it.
    private func file(_ name: String, _ data: Data = Data("a,b\n1,2\n".utf8)) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try data.write(to: url)
        return url
    }

    /// What a file no agent reads holds: not text.
    private let zip = Data([0x50, 0x4B, 0x03, 0x04, 0xFF, 0xFE, 0x00, 0x80])

    private func picture() -> NSImage {
        let image = NSImage(size: CGSize(width: 64, height: 64))
        image.lockFocus()
        NSColor.systemTeal.drawSwatch(in: CGRect(x: 0, y: 0, width: 64, height: 64))
        image.unlockFocus()
        return image
    }

    /// A model on the start screen, or with one session open that is ready for a message; `core` nil for no Core.
    private func model(_ core: GatedCore?, session: Bool) throws -> SessionsModel {
        let connection = try core.map {
            CoreConnection(endpoint: try CoreEndpoint("http://127.0.0.1:7420"), token: "t", transport: $0)
        }
        let stores = CoreStores()
        let at = Date(timeIntervalSince1970: 1_797_087_600)
        stores.projects.load([
            Project(id: "p1", name: "Demo", repoUrl: nil, defaultBranch: nil, createdAt: at, updatedAt: at)
        ])
        stores.runners.load([
            Runner(
                id: "r", name: "box", platform: "linux", online: true,
                agents: [.init(id: "claude", name: "Claude Code", ready: true)], version: nil, lastSeenAt: nil)
        ])
        if session {
            stores.sessions.load([
                Session(
                    id: "a", projectId: "p1", runnerId: "r", agent: "claude", title: "Task", state: .waiting,
                    branch: "b", branches: [], mode: nil, pendingAsk: nil,
                    usage: .init(input: 0, output: 0, costUsd: nil), error: nil, archived: false, createdAt: at,
                    updatedAt: at)
            ])
        }
        let model = SessionsModel(stores: stores, defaults: Scratch().defaults, remembers: false) { connection }
        model.selection = session ? "a" : nil
        return model
    }

    private func body(_ core: GatedCore, _ path: String) async throws -> [String: Any] {
        for _ in 0..<300 where !(await core.holds(path)) { try await Task.sleep(for: .milliseconds(10)) }
        let data = try #require(await core.sent(path))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func aFileIsAnImageAsItIsATextFileOrAPDFAndNothingElse() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Text is told by what the file holds: `.ts` is a video to macOS, and `Dockerfile` has no extension.
        let names = ["notes.md", "table.csv", "data.json", "paper.pdf", "main.ts", "run.log", "Dockerfile"]
        let kinds = try names.map { try #require(Attachment.file(try file($0))) }
        #expect(
            kinds.map(\.mime.rawValue) == [
                "text/markdown", "text/csv", "application/json", "application/pdf", "text/plain", "text/plain",
                "text/plain",
            ])
        #expect(kinds.allSatisfy { !$0.isImage && $0.payload._type == .file })
        // An image Core takes goes as it is; any other image becomes a PNG; anything else is refused.
        let png = try #require(Attachment.file(try file("shot.png", Data([1, 2, 3]))))
        #expect(png.isImage && png.payload._type == .image && png.data == Data([1, 2, 3]))
        let scan = try file("scan.tiff", try #require(picture().tiffRepresentation))
        let tiff = try #require(Attachment.file(scan))
        #expect(tiff.name == "scan.png" && tiff.mime == .imagePng)
        #expect(Attachment.file(try file("build.zip", zip)) == nil)
        // Sized before it is read: too large is refused like what no agent reads.
        #expect(Attachment.file(try file("huge.log", Data(count: Attachment.largest + 1))) == nil)
        #expect(Attachment.symbol("notes.md") == "doc.text" && Attachment.symbol("shot.PNG") == "photo")
    }

    @Test func aCopiedFileOrPictureIsAttachedAndCopiedTextIsLeftToTheBox() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = NSPasteboard(name: .init("attachment-tests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("just words", forType: .string)
        #expect(Attachment.pasted(on: board) == nil)
        // Words copied with a picture of themselves are still words.
        board.setData(picture().tiffRepresentation, forType: .tiff)
        #expect(Attachment.pasted(on: board) == nil)

        board.clearContents()
        board.setData(picture().tiffRepresentation, forType: .tiff)
        #expect(Attachment.pasted(on: board)?.map { $0?.name } == ["Pasted image.png"])
        // A picture copied from a web page comes with its address: the picture is what was meant.
        board.setString("https://example.com/cat.png", forType: .string)
        board.setString("https://example.com/cat.png", forType: .URL)
        #expect(Attachment.pasted(on: board)?.map { $0?.name } == ["Pasted image.png"])

        board.clearContents()
        board.writeObjects([try file("notes.md") as NSURL, try file("build.zip", zip) as NSURL])
        // A file no agent reads comes back as nil, so the box can say why nothing was attached.
        #expect(Attachment.pasted(on: board)?.map { $0?.name } == ["notes.md", nil])
    }

    @Test func attachmentsAloneGoOutWithALineNobodyTyped() async throws {
        let core = GatedCore()
        let model = try model(core, session: true)
        model.attach([Attachment(name: "notes.md", mime: .textMarkdown, data: Data("# Hi".utf8))])
        let sent = Task { await model.sendReply() }
        let body = try await body(core, "/prompt")
        #expect(body["text"] as? String == "See the attached file.")
        #expect(body["pasted"] as? [[Int]] == [[0, 22]] && body["typed"] as? Bool == false)
        let attachments = try #require(body["attachments"] as? [[String: String]])
        #expect(attachments.map { $0["type"] } == ["file"] && attachments.map { $0["name"] } == ["notes.md"])
        #expect(attachments.first?["data"] == Data("# Hi".utf8).base64EncodedString())
        // More is attached while it is on its way: only what went out leaves the box.
        let later = Attachment(name: "later.csv", mime: .textCsv, data: Data([1]))
        model.attach([later])
        await core.release("/prompt")
        await sent.value
        #expect(model.attached == [later])
    }

    @Test func tryAgainSaysWhenAMessagesFilesCanNotGoOutAgain() async throws {
        let model = try model(GatedCore(), session: true)
        // An ordinary state is never refused for attachments: here there is nothing to try again at all.
        await model.retry()
        #expect(model.problem == "There's no message to try again. Write it below.")
        // A start that failed never reaches the thread: the window that sent it still knows what it carried.
        let shot = Attachment(name: "shot.png", mime: .imagePng, data: Data([1]))
        model.noteSent("Match it", with: [shot], to: "a")
        #expect(model.waiting("a").first?.names == ["shot.png"])
        await model.retry()
        #expect(model.problem == "That message's images and files weren't kept. Send it again with them attached.")
        model.problem = nil
        // Its thread names what the last message carried.
        let sent = #"{"text":"Match it","attachments":[{"type":"image","name":"shot.png","mime_type":"image/png"}]}"#
        let row = #"{"seq":1,"at":"2027-01-01T00:00:00Z","kind":"user","data":\#(sent)}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let carried = try decoder.decode(SessionUpdateRow.self, from: Data(row.utf8))
        model.stores.histories.load("a", rows: [carried])
        await model.retry()
        #expect(model.problem == "That message's images and files weren't kept. Send it again with them attached.")
        // Words alone, sent after it, can be tried again.
        let plain = #"{"seq":2,"at":"2027-01-01T00:01:00Z","kind":"user","data":{"text":"Thanks"}}"#
        let words = try decoder.decode(SessionUpdateRow.self, from: Data(plain.utf8))
        model.stores.histories.load("a", rows: [carried, words])
        #expect(!model.lastCarriedAttachments("a"))
    }

    @Test func tryAgainKnowsAFailedStartOfAttachmentsAloneByItsLine() async throws {
        // Nothing in the thread, nothing this window sent: the app's own line is all that says it.
        let model = try model(GatedCore(), session: true)
        var failed = try #require(model.stores.sessions["a"])
        failed.state = .failed
        failed.prompt = "See the attached files."
        model.stores.sessions.upsert(failed)
        await model.retry()
        #expect(
            model.problem
                == "That message's images and files weren't kept. Start a new AI Session with them attached.")
    }

    @Test func withoutADraftPerSessionWhatWasAttachedGoesWithTheWords() throws {
        let model = try model(GatedCore(), session: true)
        model.defaults.set(false, forKey: Prefs.keepDraft.key)
        model.attach([Attachment(name: "notes.md", mime: .textMarkdown, data: Data("# Hi".utf8))])
        model.selection = nil
        #expect(model.attachments["a"] == nil)
        model.attach([Attachment(name: "shot.png", mime: .imagePng, data: Data([1]))])
        model.selection = "a"
        #expect(model.draft.attachments.isEmpty)
    }

    @Test func aDropLandsInTheBoxItWasDroppedOnWhateverIsOpenWhenItLoads() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try model(GatedCore(), session: true)
        #expect(model.take([NSItemProvider(object: try file("notes.md") as NSURL)]))
        model.selection = nil
        for _ in 0..<300 where model.attachments["a"] == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.attachments["a"]?.map(\.name) == ["notes.md"] && model.draft.attachments.isEmpty)
    }

    @Test func aNewSessionsFirstPromptCarriesWhatIsAttached() async throws {
        let core = GatedCore()
        let model = try model(core, session: false)
        model.attach([
            Attachment(name: "shot.png", mime: .imagePng, data: Data([1])),
            Attachment(name: "wide.png", mime: .imagePng, data: Data([2])),
        ])
        #expect(model.draft.attachments.count == 2 && model.attachments.isEmpty)
        model.draft.prompt.edited = "Match these"
        let started = Task { await model.start() }
        let body = try await body(core, "/sessions")
        #expect(body["prompt"] as? String == "Match these")
        #expect((body["attachments"] as? [[String: String]])?.map { $0["name"] } == ["shot.png", "wide.png"])
        // Core didn't take it (the fake answers no session): what was attached stays in the box.
        await core.release("/sessions")
        await started.value
        #expect(model.draft.attachments.count == 2)
    }

    @Test func anUnqueuedMessageComesBackWithWhatWasAttachedAndWithoutTheAppsOwnLine() async throws {
        let model = try model(GatedCore(), session: true)
        var busy = try #require(model.stores.sessions["a"])
        busy.state = .working
        model.stores.sessions.upsert(busy)
        let notes = Attachment(name: "notes.md", mime: .textMarkdown, data: Data("# Hi".utf8))
        model.attach([notes])
        await model.sendReply()
        let queued = try #require(model.waiting("a").first)
        #expect(queued.queued && queued.text == "See the attached file." && model.attached.isEmpty)
        model.unqueue(queued, from: "a")
        #expect(model.reply.isEmpty && model.attached == [notes])
    }

    @Test func aMessageCarriesAtMostFourOfFiveMegabytesEachAndTenTogether() throws {
        let model = try model(GatedCore(), session: true)
        let small = (1...5).map { Attachment(name: "\($0).csv", mime: .textCsv, data: Data([UInt8($0)])) }
        model.attach(small)
        #expect(model.attached.map(\.name) == ["1.csv", "2.csv", "3.csv", "4.csv"])
        #expect(model.problem == "A message carries at most four images or files.")
        model.detach(small[0])
        model.attach([Attachment(name: "big.pdf", mime: .applicationPdf, data: Data(count: Attachment.largest + 1))])
        #expect(model.attached.count == 3 && model.problem == "Each image or file can be at most 5 MB.")
        model.attach([Attachment(name: "empty.txt", mime: .textPlain, data: Data())])
        #expect(model.attached.count == 3 && model.problem == "An empty file can't be attached.")

        // Two at their largest fill a message: all of it reaches a machine as one frame.
        model.attached = []
        let full = (1...3).map { Attachment(name: "\($0).pdf", mime: .applicationPdf, data: Data(count: 5_000_000)) }
        model.attach(full)
        #expect(model.attached == Array(full.prefix(2)))
        #expect(model.problem == "The images and files of one message can be at most 10 MB together.")
    }

    /// The folder pictures are written to, when asked for (`TEST_RUNNER_AINKRAD_SHOTS=… ak test mac`).
    nonisolated static let folder = ProcessInfo.processInfo.environment["AINKRAD_SHOTS"]

    /// Both boxes with an image and two files attached, at the widths a tiled window gets, night and day.
    @Test(.enabled(if: folder != nil)) func bothBoxesDrawWithWhatIsAttached() async throws {
        let attached = [
            try #require(Attachment.png(picture(), name: "home-screen.png")),
            Attachment(name: "notes.md", mime: .textMarkdown, data: Data("# Hi".utf8)),
            Attachment(name: "quarterly-plan-with-a-very-long-name.pdf", mime: .applicationPdf, data: Data([1])),
        ]
        for (name, session) in [("attach-start", false), ("attach-reply", true)] {
            let model = try model(nil, session: session)
            model.attach(attached)
            for night in [true, false] {
                for width: CGFloat in [640, 900, 1400] {
                    try await draw(model, name, width: width, night: night)
                }
            }
        }
    }

    private func draw(_ model: SessionsModel, _ name: String, width: CGFloat, night: Bool) async throws {
        // Over the wallpaper, as in the app: glass over nothing draws as a blank slab.
        let root = ZStack {
            WallpaperView(nil, theme: night ? .night : .day)
            SessionDetail(window: width)
        }
        .environment(model)
        .environment(ProjectsModel(stores: CoreStores()) { nil })
        .environment(ShellModel(defaults: Scratch().defaults))
        .coreTheme()
        .frame(width: width, height: 700)
        let window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        // Closed by the test, released by Swift: AppKit must not release it too.
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(800))
        guard let folder = Self.folder, let png = try await WindowShot.png(host) else { return }
        try png.write(
            to: URL(fileURLWithPath: folder).appending(path: "\(name)-\(Int(width))-\(night ? "night" : "day").png"))
    }
}
