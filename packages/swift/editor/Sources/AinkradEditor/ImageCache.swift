import AppKit

/// Images from a URL (`https`, `http`, `file`, `data`), loaded once off the main actor and kept for the process.
@MainActor
final class ImageCache {
    // ponytail: unbounded and shared by nothing; a note has a handful of images. Add an LRU if notes grow galleries.
    private var images: [String: NSImage] = [:]
    private var loading: Set<String> = []
    var onLoad: (() -> Void)?

    func image(for url: String) -> NSImage? { images[url] }

    /// Height over width, once loaded.
    func aspect(for url: String) -> CGFloat? {
        guard let size = images[url]?.size, size.width > 0 else { return nil }
        return size.height / size.width
    }

    func load(_ url: String) {
        guard images[url] == nil, !loading.contains(url), let source = URL(string: url) else { return }
        loading.insert(url)
        Task {
            let data = await Self.fetch(source)
            loading.remove(url)
            guard let data, let image = NSImage(data: data) else { return }
            images[url] = image
            onLoad?()
        }
    }

    private nonisolated static func fetch(_ url: URL) async -> Data? {
        switch url.scheme {
        case "https", "http":
            return try? await URLSession.shared.data(from: url).0
        case "file":
            return try? Data(contentsOf: url)
        case "data":
            return decodeDataURL(url.absoluteString)
        default:
            return nil
        }
    }

    /// `data:[type][;base64],payload`.
    nonisolated static func decodeDataURL(_ string: String) -> Data? {
        guard let comma = string.firstIndex(of: ",") else { return nil }
        let header = string[..<comma]
        let payload = String(string[string.index(after: comma)...])
        if header.hasSuffix(";base64") { return Data(base64Encoded: payload) }
        return payload.removingPercentEncoding.map { Data($0.utf8) }
    }
}
