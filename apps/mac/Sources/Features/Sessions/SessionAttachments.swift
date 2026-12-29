import AinkradKit
import AinkradUI
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// An image going out with the next message: dropped, pasted or picked.
struct ImageAttachment: Equatable, Identifiable, Sendable {
    typealias Payload = Operations.PromptSession.Input.Body.JsonPayload.AttachmentsPayloadPayload

    let id = UUID()
    let name: String
    let mime: Payload.MimeTypePayload
    let data: Data

    /// The most a message carries, and the most each image may weigh (Core checks both too).
    static let most = 4
    static let largest = 5_000_000

    var payload: Payload { .init(_type: .image, mimeType: mime, data: data.base64EncodedString(), name: name) }

    /// A file as it is when it's PNG, JPEG, GIF or WebP; any other image becomes PNG; nil when it isn't an image.
    static func file(_ url: URL) -> ImageAttachment? {
        let kinds: [String: Payload.MimeTypePayload] = [
            "png": .imagePng, "jpg": .imageJpeg, "jpeg": .imageJpeg, "gif": .imageGif, "webp": .imageWebp,
        ]
        if let mime = kinds[url.pathExtension.lowercased()], let data = try? Data(contentsOf: url) {
            return ImageAttachment(name: url.lastPathComponent, mime: mime, data: data)
        }
        return NSImage(contentsOf: url).flatMap {
            png($0, name: url.deletingPathExtension().lastPathComponent + ".png")
        }
    }

    /// An image from the clipboard or a drag, as PNG.
    static func png(_ image: NSImage, name: String = "Pasted image.png") -> ImageAttachment? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
            let data = bitmap.representation(using: .png, properties: [:])
        else { return nil }
        return ImageAttachment(name: name, mime: .imagePng, data: data)
    }

    /// The images on a pasteboard: copied image files, else a copied picture (a screenshot). Empty for plain text.
    @MainActor static func pasted(_ board: NSPasteboard) -> [ImageAttachment] {
        let urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let files = urls.compactMap(file)
        if !files.isEmpty { return files }
        guard board.availableType(from: [.png, .tiff]) != nil,
            let image = (board.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first
        else { return [] }
        return png(image).map { [$0] } ?? []
    }

    /// Images from item providers (a drop or a paste): each one is handed to `found` as it loads.
    static func load(_ providers: [NSItemProvider], found: @escaping @MainActor @Sendable (ImageAttachment) -> Void) {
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

/// The images waiting to go with the next message, each with a button to take it off.
struct AttachmentStrip: View {
    let images: [ImageAttachment]
    let remove: (ImageAttachment) -> Void

    /// Each image's square thumbnail.
    private static let thumbnail = Space.s8 + Space.s4

    var body: some View {
        HStack(spacing: Space.s2) {
            ForEach(images) { image in
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let picture = NSImage(data: image.data) {
                            Image(nsImage: picture).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo").foregroundStyle(GlassInk.tertiary)
                        }
                    }
                    .frame(width: Self.thumbnail - Space.s1, height: Self.thumbnail - Space.s1)
                    .clipShape(coreShape(Radius.control - Space.s1 / 2))
                    // A dark image vanished on the dark composer, leaving only its ×: it sits in a lighter well.
                    .padding(Space.s1 / 2)
                    .coreWell(radius: Radius.control)
                    .help(image.name)
                    CoreIconButton(symbol: "xmark", label: "Remove \(image.name)") { remove(image) }
                        .controlSize(.mini)
                        .offset(x: Space.s1, y: -Space.s1)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Picks images from disk for the next message.
@MainActor
func pickImages() -> [ImageAttachment] {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.allowsMultipleSelection = true
    panel.message = "Pick images to send with your message"
    guard panel.runModal() == .OK else { return [] }
    return panel.urls.compactMap(ImageAttachment.file)
}
