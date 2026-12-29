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

    /// The most a message carries, and the most each one may weigh (Core checks both too).
    static let most = 4
    static let largest = 5_000_000

    /// A picture, as against a text file or a PDF.
    var isImage: Bool {
        switch mime {
        case .imagePng, .imageJpeg, .imageGif, .imageWebp: true
        default: false
        }
    }

    var payload: Payload {
        .init(_type: isImage ? .image : .file, mimeType: mime, data: data.base64EncodedString(), name: name)
    }

    /// What a message with nothing written says it carries.
    static func caption(_ items: [Attachment]) -> String {
        let pictures = items.allSatisfy(\.isImage)
        let many = items.count > 1
        return "See the attached \(pictures ? "image" : "file")\(many ? "s" : "")."
    }

    /// A file as it is when it's PNG, JPEG, GIF, WebP, text, Markdown, CSV, JSON or a PDF; any other image becomes
    /// PNG; nil when it is neither.
    static func file(_ url: URL) -> Attachment? {
        let kinds: [String: Payload.MimeTypePayload] = [
            "png": .imagePng, "jpg": .imageJpeg, "jpeg": .imageJpeg, "gif": .imageGif, "webp": .imageWebp,
            "txt": .textPlain, "text": .textPlain, "log": .textPlain, "md": .textMarkdown,
            "markdown": .textMarkdown, "csv": .textCsv, "json": .applicationJson, "pdf": .applicationPdf,
        ]
        if let mime = kinds[url.pathExtension.lowercased()], let data = try? Data(contentsOf: url) {
            return Attachment(name: url.lastPathComponent, mime: mime, data: data)
        }
        return NSImage(contentsOf: url).flatMap {
            png($0, name: url.deletingPathExtension().lastPathComponent + ".png")
        }
    }

    /// An image from the clipboard or a drag, as PNG.
    static func png(_ image: NSImage, name: String = "Pasted image.png") -> Attachment? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
            let data = bitmap.representation(using: .png, properties: [:])
        else { return nil }
        return Attachment(name: name, mime: .imagePng, data: data)
    }

    /// What is on a pasteboard to attach: copied files, else a copied picture (a screenshot). Empty for plain text.
    @MainActor static func pasted(_ board: NSPasteboard) -> [Attachment] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = board.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        let files = urls.compactMap(file)
        if !files.isEmpty { return files }
        guard board.availableType(from: [.png, .tiff]) != nil,
            let image = (board.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first
        else { return [] }
        return png(image).map { [$0] } ?? []
    }

    /// Attachments from item providers (a drop or a paste): each one is handed to `found` as it loads.
    static func load(_ providers: [NSItemProvider], found: @escaping @MainActor @Sendable (Attachment) -> Void) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let image = url.flatMap(file) else { return }
                    Task { @MainActor in found(image) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let image = data.flatMap(NSImage.init(data:)).flatMap({ png($0) }) else { return }
                    Task { @MainActor in found(image) }
                }
            }
        }
    }
}

/// The images and files waiting to go with the next message, each with a button to take it off.
struct AttachmentStrip: View {
    let attachments: [Attachment]
    let remove: (Attachment) -> Void

    /// Each attachment's square thumbnail.
    private static let thumbnail = Space.s8 + Space.s4

    var body: some View {
        HStack(spacing: Space.s2) {
            ForEach(attachments) { attachment in
                ZStack(alignment: .topTrailing) {
                    Group {
                        if attachment.isImage, let picture = NSImage(data: attachment.data) {
                            Image(nsImage: picture).resizable().scaledToFill()
                        } else if attachment.isImage {
                            Image(systemName: "photo").foregroundStyle(GlassInk.tertiary)
                        } else {
                            // A file has no picture: its symbol, and its name under it.
                            VStack(spacing: Space.s1) {
                                Image(systemName: "doc.text").foregroundStyle(GlassInk.tertiary)
                                Text(attachment.name).coreFont(size: MacTextSize.meta)
                                    .foregroundStyle(GlassInk.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            .padding(.horizontal, Space.s1)
                        }
                    }
                    .frame(width: Self.thumbnail - Space.s1, height: Self.thumbnail - Space.s1)
                    .clipShape(coreShape(Radius.control - Space.s1 / 2))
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

/// Picks images and files from disk for the next message.
@MainActor
func pickAttachments() -> [Attachment] {
    let panel = NSOpenPanel()
    let markdown = UTType(filenameExtension: "md")
    panel.allowedContentTypes = [.image, .pdf, .plainText, .json, .commaSeparatedText] + [markdown].compactMap { $0 }
    panel.allowsMultipleSelection = true
    panel.message = "Pick images or files to send with your message"
    guard panel.runModal() == .OK else { return [] }
    return panel.urls.compactMap(Attachment.file)
}
