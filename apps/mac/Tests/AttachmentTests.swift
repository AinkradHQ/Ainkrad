import Foundation
import Testing

@testable import AinkradMac

@MainActor
struct AttachmentTests {
    private func write(_ name: String, _ text: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func textAndPdfFilesAreSentAsFiles() throws {
        let notes = try #require(Attachment.file(try write("notes.md", "# Hi")))
        #expect(notes.mime == .textMarkdown)
        #expect(!notes.isImage)
        #expect(notes.payload._type == .file)
        let paper = try #require(Attachment.file(try write("a.pdf", "%PDF")))
        #expect(paper.mime == .applicationPdf)
    }

    @Test func aFileOfAnotherTypeIsNotAttached() throws {
        #expect(Attachment.file(try write("run.exe", "MZ")) == nil)
    }

    @Test func anImageIsSentAsAnImage() {
        let shot = Attachment(name: "shot.png", mime: .imagePng, data: Data([1]))
        #expect(shot.isImage)
        #expect(shot.payload._type == .image)
    }

    @Test func aMessageWithNothingWrittenSaysWhatItCarries() {
        let image = Attachment(name: "a.png", mime: .imagePng, data: Data([1]))
        let file = Attachment(name: "a.txt", mime: .textPlain, data: Data([1]))
        #expect(Attachment.caption([image]) == "See the attached image.")
        #expect(Attachment.caption([image, image]) == "See the attached images.")
        #expect(Attachment.caption([image, file]) == "See the attached files.")
    }

    @Test func theStartScreensBoxKeepsItsAttachmentsUntilItStarts() {
        let scratch = Scratch()
        let model = SessionsModel(stores: CoreStores(), defaults: scratch.defaults, remembers: false) { nil }
        model.selection = nil
        model.attach([Attachment(name: "a.txt", mime: .textPlain, data: Data([1]))])
        #expect(model.draft.attachments.map(\.name) == ["a.txt"])
        #expect(model.attachments.isEmpty)
        model.detach(model.draft.attachments[0])
        #expect(model.draft.attachments.isEmpty)
    }
}
