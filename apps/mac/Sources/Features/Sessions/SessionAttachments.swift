import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// An image or a file going out with the next message: dropped, pasted or picked.
struct Attachment: Equatable, Identifiable, Sendable {
    typealias Payload = Components.Schemas.Attachment

    let id = UUID()
    let name: String
    let mime: Payload.MimeTypePayload
    let data: Data

    /// The most a message carries, and the most each one and all of them may weigh (Core checks them too).
    static let most = 4
    static let largest = 5_000_000
    static let together = 10_000_000
    /// Said when something dropped or pasted is neither.
    static let unknown = "Only images, text files and PDFs of up to 5 MB can be attached."

    /// The types that go as they are, by file extension.
    private static let kinds: [String: Payload.MimeTypePayload] = [
        "png": .imagePng, "jpg": .imageJpeg, "jpeg": .imageJpeg, "gif": .imageGif, "webp": .imageWebp,
        "md": .textMarkdown, "markdown": .textMarkdown, "csv": .textCsv, "json": .applicationJson,
        "pdf": .applicationPdf,
    ]

    /// A picture, as against a file the agent reads.
    var isImage: Bool { mime.rawValue.hasPrefix("image/") }

    var payload: Payload {
        .init(_type: isImage ? .image : .file, mimeType: mime, data: data.base64EncodedString(), name: name)
    }

    /// Why it can't go with `others` on one message, as Core would say; nil when it can.
    func refusal(beside others: [Attachment]) -> String? {
        if data.isEmpty { return "An empty file can't be attached." }
        if data.count > Self.largest { return "Each image or file can be at most 5 MB." }
        if others.count >= Self.most { return "A message carries at most four images or files." }
        let weight = others.reduce(data.count) { $0 + $1.data.count }
        return weight > Self.together ? "The images and files of one message can be at most 10 MB together." : nil
    }

    /// The symbol beside a sent attachment's name, which is all the thread keeps of it.
    static func symbol(_ name: String) -> String {
        kinds[(name as NSString).pathExtension.lowercased()]?.rawValue.hasPrefix("image/") == true
            ? "photo" : "doc.text"
    }

    /// The line attachments go out under when nothing was written (Core takes no prompt without words).
    static func caption(_ attached: [Attachment]) -> String {
        let noun = attached.allSatisfy(\.isImage) ? "image" : "file"
        return "See the attached \(noun)\(attached.count == 1 ? "" : "s")."
    }

    /// Whether `text` is such a line: all there was of a message that was attachments alone.
    static func isCaption(_ text: String) -> Bool {
        ["image", "images", "file", "files"].contains { text == "See the attached \($0)." }
    }

    /// The words that go out with `attached`: what was written, or for attachments sent alone their caption, marked
    /// as nobody's typing.
    static func words(_ written: String, pasted: PastedText, with attached: [Attachment]) -> (String, PastedText) {
        guard written.isEmpty, !attached.isEmpty else { return (written, pasted) }
        return (caption(attached), .foreign(caption(attached)))
    }

    /// A file as it is when it's an image Core takes, a PDF, or text of any kind (Markdown, CSV, JSON, code, a log),
    /// of up to 5 MB; any other image becomes a PNG; nil when it is none of them.
    static func file(_ url: URL) -> Attachment? {
        let known = kinds[url.pathExtension.lowercased()]
        if known == nil, UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            return NSImage(contentsOf: url).flatMap {
                png($0, name: url.deletingPathExtension().lastPathComponent + ".png")
            }
        }
        // Sized before it is read: a log can be gigabytes.
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= largest,
            let data = try? Data(contentsOf: url)
        else { return nil }
        // Text is told by what it holds, not by its name: `main.ts` and `Dockerfile` say nothing of it.
        guard let mime = known ?? (String(data: data, encoding: .utf8) == nil ? nil : .textPlain) else { return nil }
        return Attachment(name: url.lastPathComponent, mime: mime, data: data)
    }

    /// An image from the clipboard or a drag, as PNG.
    static func png(_ image: NSImage, name: String = "Pasted image.png") -> Attachment? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
            let data = bitmap.representation(using: .png, properties: [:])
        else { return nil }
        return Attachment(name: name, mime: .imagePng, data: data)
    }

    /// What a pasteboard holds to attach: copied files, else a copied picture (a screenshot); nil when it holds
    /// neither, and the box pastes it as text. Until it is one of the two only its types are read, so macOS shows
    /// no paste alert for text.
    @MainActor static func pasted(on board: NSPasteboard) -> [Attachment?]? {
        if board.availableType(from: [.fileURL]) != nil {
            let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            return (files as? [URL])?.map(file)
        }
        // Words copied from a document often come with a picture of themselves: the words are what was meant. A
        // picture copied from a web page comes with its address instead.
        let words = board.availableType(from: [.string]) != nil && board.availableType(from: [.URL]) == nil
        guard !words, board.availableType(from: [.png, .tiff]) != nil else { return nil }
        return [NSImage(pasteboard: board).flatMap { png($0) }]
    }

    /// What item providers carry (a drop): each one is handed to `found` as it loads, nil when it can't be attached.
    static func load(_ providers: [NSItemProvider], found: @escaping @MainActor @Sendable (Attachment?) -> Void) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    let item = url.flatMap(file)
                    Task { @MainActor in found(item) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    let item = data.flatMap(NSImage.init(data:)).flatMap { png($0) }
                    Task { @MainActor in found(item) }
                }
            }
        }
    }
}

/// The images and files waiting to go with the next message, each with a button to take it off.
struct AttachmentStrip: View {
    let attachments: [Attachment]
    let remove: (Attachment) -> Void

    /// Each image's square thumbnail, and the most room a file's name gets beside its symbol.
    private static let thumbnail = Space.s8 + Space.s4
    private static let nameWidth = Space.s8 * 4

    var body: some View {
        HStack(spacing: Space.s2) {
            ForEach(attachments) { attachment in
                ZStack(alignment: .topTrailing) {
                    Group {
                        if !attachment.isImage {
                            Label(attachment.name, systemImage: "doc.text")
                                .coreFont(size: MacTextSize.detail)
                                .foregroundStyle(GlassInk.secondary)
                                .lineLimit(1).truncationMode(.middle)
                                .padding(.horizontal, Space.s2)
                                // As wide as its name, up to `nameWidth`.
                                .frame(maxWidth: Self.nameWidth)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(height: Self.thumbnail - Space.s1)
                        } else {
                            Group {
                                if let picture = NSImage(data: attachment.data) {
                                    Image(nsImage: picture).resizable().scaledToFill()
                                } else {
                                    Image(systemName: "photo").foregroundStyle(GlassInk.tertiary)
                                }
                            }
                            .frame(width: Self.thumbnail - Space.s1, height: Self.thumbnail - Space.s1)
                            .clipShape(coreShape(Radius.control - Space.s1 / 2))
                        }
                    }
                    // A dark image vanished on the dark composer, leaving only its ×: it sits in a lighter well.
                    .padding(Space.s1 / 2)
                    .coreWell(radius: Radius.control)
                    .help(attachment.name)
                    CoreIconButton(symbol: "xmark", label: "Remove \(attachment.name)") { remove(attachment) }
                        .controlSize(.mini)
                        .offset(x: Space.s1, y: -Space.s1)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The paperclip in a prompt box's tools: picks images and files from disk for the open box's next message.
struct AttachButton: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        CoreIconButton(symbol: "paperclip", label: "Attach images or files") {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.message = "Pick images or files to send with your message"
            if panel.runModal() == .OK { model.attach(files: panel.urls) }
        }
        .help("Attach images or files to send with your message, or drop or paste them")
    }
}
