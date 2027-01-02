import AinkradUI
import AppKit
import Observation
import UniformTypeIdentifiers

/// The desktop's wallpaper (Settings → Appearance → Wallpaper): one of Ainkrad's wallpapers, a photo from Unsplash (by
/// way of Picsum, no key needed), or the person's own picture. Tide and Plain ship in the app; the others ship as
/// previews only and download, night and day, the first time they are picked, into Application Support. The photo and
/// the picture are kept there too, one of each, so they survive the original moving or going offline.
@MainActor @Observable
final class Wallpapers {
    enum Choice: Equatable {
        case builtIn(CoreWallpaper)
        case photo
        case picture

        /// How it is stored: the wallpaper's name, or "photo" / "picture".
        var storageValue: String {
            switch self {
            case .builtIn(let wall): wall.rawValue
            case .photo: "photo"
            case .picture: "picture"
            }
        }

        init?(storageValue: String) {
            switch storageValue {
            case "photo": self = .photo
            case "picture": self = .picture
            default:
                guard let wall = CoreWallpaper(rawValue: storageValue), Wallpapers.offered.contains(wall) else {
                    return nil
                }
                self = .builtIn(wall)
            }
        }
    }

    static let shared = Wallpapers()
    /// Every wallpaper offered: all but Sky, whose images the app does not ship.
    nonisolated static let offered = CoreWallpaper.allCases.filter { $0 != .sky }
    /// Drawn from the app itself, with nothing to download.
    static let bundled: Set<CoreWallpaper> = [.tide, .plain]
    static let standard = CoreWallpaper.tide
    /// The kinds of picture a person may choose.
    static let pictureTypes: [UTType] = [.jpeg, .png, .heic]
    /// Where the full wallpapers are fetched from, `wall-<name>-<night|day>.heic`. A `mac.wallpaper.source` default
    /// replaces it (a local server in tests and demos).
    /// They are the old Core app's, public in its repo, pinned to one commit so they never change under the app.
    static let source = URL(
        string:
            "https://raw.githubusercontent.com/AinkradHQ/AinkradCoreApp/bd13807fd5f8b8b220fcdeb532d9b10509ce2dec/App/Mac/Wallpapers/"
    )!

    private enum Key {
        static let choice = "mac.wallpaper"
        static let picture = "mac.wallpaper.custom"
        static let source = "mac.wallpaper.source"
        static let photo = "mac.wallpaper.photo"
    }

    private(set) var choice: Choice
    /// The person's picture, once chosen; it stays offered after another wallpaper is picked.
    private(set) var picture: NSImage?
    /// The Unsplash photo last picked, with its image; it stays offered after another wallpaper is picked.
    private(set) var photo: OnlinePhoto?
    private(set) var photoImage: NSImage?
    /// What is being fetched right now: a wallpaper's name or a photo's id. One at a time.
    private(set) var downloading: String?
    /// Why the last pick or picture failed, for the Settings page; cleared by the next success.
    private(set) var problem: String?
    /// The wallpapers on this Mac: shipped, or downloaded before.
    private(set) var ready: Set<CoreWallpaper>

    /// Unsplash photos listed so far, page by page (Settings shows them; they survive closing Settings).
    private(set) var photos: [OnlinePhoto] = []
    private(set) var photosLoading = false
    private(set) var photosFailed = false
    @ObservationIgnored private var nextPhotoPage = 1

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let fetch: @Sendable (URL) async throws -> Data
    /// The chosen downloaded wallpaper, decoded once per theme (two images at most).
    @ObservationIgnored private var decoded: [CoreTheme: NSImage] = [:]

    init(
        defaults: UserDefaults = .standard, folder: URL = Wallpapers.defaultFolder,
        fetch: @escaping @Sendable (URL) async throws -> Data = Wallpapers.download
    ) {
        self.defaults = defaults
        self.folder = folder
        self.fetch = fetch
        let saved = defaults.string(forKey: Key.picture).flatMap { NSImage(contentsOf: folder.appending(path: $0)) }
        if saved == nil { defaults.removeObject(forKey: Key.picture) }
        picture = saved
        let photo = defaults.data(forKey: Key.photo)
            .flatMap { try? JSONDecoder().decode(OnlinePhoto.self, from: $0) }
            .flatMap { $0.hasValidID ? $0 : nil }
        let photoImage = photo.flatMap { NSImage(contentsOf: folder.appending(path: $0.file)) }
        if photoImage == nil { defaults.removeObject(forKey: Key.photo) }
        self.photo = photoImage == nil ? nil : photo
        self.photoImage = photoImage
        let ready = Self.bundled.union(
            Self.offered.filter { wall in
                CoreTheme.allCases.allSatisfy {
                    FileManager.default.fileExists(atPath: Self.file(wall, $0, in: folder).path)
                }
            })
        self.ready = ready
        // A choice whose files went missing falls back to the standard wallpaper.
        let stored = defaults.string(forKey: Key.choice).flatMap(Choice.init(storageValue:))
        choice =
            switch stored {
            case .picture? where saved != nil: .picture
            case .photo? where photoImage != nil: .photo
            case .builtIn(let wall)? where ready.contains(wall): .builtIn(wall)
            default: .builtIn(Self.standard)
            }
    }

    static var defaultFolder: URL {
        URL.applicationSupportDirectory.appending(path: "Ainkrad/Wallpaper", directoryHint: .isDirectory)
    }

    // MARK: Drawing

    /// The image to draw for `theme`: the picture, or a downloaded wallpaper. Nil means AinkradUI's `WallpaperView` draws
    /// the choice from the app bundle.
    func image(for theme: CoreTheme) -> NSImage? {
        switch choice {
        case .picture: return picture
        case .photo: return photoImage
        case .builtIn(let wall):
            guard !Self.bundled.contains(wall) else { return nil }
            if let hit = decoded[theme] { return hit }
            let image = NSImage(contentsOf: file(wall, theme))
            decoded[theme] = image
            return image
        }
    }

    // MARK: Choosing

    /// Makes `wall` the desktop, fetching it first when needed. On failure the desktop stays as it was.
    func pick(_ wall: CoreWallpaper) async {
        guard downloading == nil else { return }
        if !ready.contains(wall) {
            downloading = wall.rawValue
            defer { downloading = nil }
            do {
                try await save(wall)
            } catch {
                problem = "\(wall.title) couldn't be downloaded. Check the connection and try again."
                return
            }
        }
        set(.builtIn(wall))
    }

    /// Downloads an Unsplash photo and makes it the desktop, replacing the previous photo. On failure the desktop stays.
    func pick(_ new: OnlinePhoto) async {
        guard downloading == nil else { return }
        if new == photo {
            set(.photo)
            return
        }
        downloading = new.id
        defer { downloading = nil }
        do {
            let data = try await fetch(Picsum.image(new.id))
            guard let image = NSImage(data: data), image.isValid else { throw PictureError.unreadable }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appending(path: new.file), options: .atomic)
            if let old = photo, old.file != new.file {
                try? FileManager.default.removeItem(at: folder.appending(path: old.file))
            }
            defaults.set(try JSONEncoder().encode(new), forKey: Key.photo)
            photo = new
            photoImage = image
            set(.photo)
        } catch {
            problem = "That photo couldn't be downloaded. Check the connection and try again."
        }
    }

    /// Shows the person's picture again.
    func usePicture() {
        if picture != nil { set(.picture) }
    }

    enum PictureError: Error { case unreadable }

    /// Copies `source` in and makes it the desktop, replacing the previous picture. A file that is not a readable
    /// picture leaves the desktop as it was and says why.
    func choose(_ source: URL) {
        do {
            try copyIn(source)
        } catch {
            problem = "That picture can't be read. Choose a JPEG, PNG or HEIC file."
        }
    }

    private func copyIn(_ source: URL) throws {
        let ext = source.pathExtension.lowercased()
        guard let type = UTType(filenameExtension: ext), Self.pictureTypes.contains(where: type.conforms(to:)) else {
            throw PictureError.unreadable
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "custom-\(UUID().uuidString).\(ext)"
        let target = folder.appending(path: name)
        try FileManager.default.copyItem(at: source, to: target)
        guard let image = NSImage(contentsOf: target), image.isValid else {
            try? FileManager.default.removeItem(at: target)
            throw PictureError.unreadable
        }
        if let old = defaults.string(forKey: Key.picture) {
            try? FileManager.default.removeItem(at: folder.appending(path: old))
        }
        defaults.set(name, forKey: Key.picture)
        picture = image
        set(.picture)
    }

    private func set(_ new: Choice) {
        decoded = [:]
        choice = new
        problem = nil
        defaults.set(new.storageValue, forKey: Key.choice)
    }

    // MARK: Unsplash list

    /// Lists the next page of Unsplash photos; a failure is kept for the page to offer "Try again".
    func loadMorePhotos() async {
        guard !photosLoading else { return }
        photosLoading = true
        defer { photosLoading = false }
        do {
            photos += try await Picsum.page(nextPhotoPage, fetch: fetch)
            nextPhotoPage += 1
            photosFailed = false
        } catch {
            photosFailed = true
        }
    }

    /// A photo's small preview, tried a few times: one failed request must not leave its tile empty for good. Nil when
    /// none of them brought a picture.
    func thumbnail(_ id: String, wait: Duration = .seconds(1)) async -> NSImage? {
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: wait * attempt) }
            if Task.isCancelled { break }
            if let data = try? await fetch(Picsum.thumb(id)), let image = NSImage(data: data), image.isValid {
                return image
            }
        }
        return nil
    }

    // MARK: Files

    private func file(_ wall: CoreWallpaper, _ theme: CoreTheme) -> URL { Self.file(wall, theme, in: folder) }

    private static func file(_ wall: CoreWallpaper, _ theme: CoreTheme, in folder: URL) -> URL {
        folder.appending(path: "wall-\(wall.rawValue)-\(theme.rawValue).heic")
    }

    /// Fetches night and day, checks each is an image, and only then moves both in: a failure leaves nothing half-saved.
    private func save(_ wall: CoreWallpaper) async throws {
        let base = defaults.string(forKey: Key.source).flatMap(URL.init(string:)) ?? Self.source
        var fetched: [(Data, URL)] = []
        for theme in CoreTheme.allCases {
            let target = file(wall, theme)
            let data = try await fetch(base.appending(path: target.lastPathComponent))
            guard NSImage(data: data)?.isValid == true else { throw PictureError.unreadable }
            fetched.append((data, target))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (data, target) in fetched { try data.write(to: target, options: .atomic) }
        ready.insert(wall)
    }

    nonisolated static func download(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

/// A photo from Unsplash, as Picsum lists it: who took it and its Unsplash page, for the credit.
struct OnlinePhoto: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let author: String
    let url: URL

    /// Its file in the wallpaper folder.
    var file: String { "photo-\(id).jpg" }

    /// Picsum ids are digits. Anything else (from the network or a damaged preference) is refused, so an id can never
    /// reach outside the wallpaper folder or break a URL.
    var hasValidID: Bool { !id.isEmpty && id.allSatisfy { $0.isASCII && $0.isNumber } }
}

/// Picsum Photos (picsum.photos): Unsplash photos, free under the Unsplash License, with no key or account.
enum Picsum {
    /// A desktop-sized copy (16:10, 2880 × 1800).
    static func image(_ id: String) -> URL { URL(string: "https://picsum.photos/id/\(id)/2880/1800")! }
    static func thumb(_ id: String) -> URL { URL(string: "https://picsum.photos/id/\(id)/320/200")! }

    /// One page of the list, landscape photos only (a portrait one crops badly on a desktop).
    static func page(
        _ number: Int, fetch: @Sendable (URL) async throws -> Data
    ) async throws -> [OnlinePhoto] {
        struct Entry: Decodable {
            let id: String
            let author: String
            let width: Int
            let height: Int
            let url: URL
        }
        let list = URL(string: "https://picsum.photos/v2/list?page=\(number)&limit=60")!
        return try JSONDecoder().decode([Entry].self, from: await fetch(list))
            .filter { $0.width > $0.height }
            .map { OnlinePhoto(id: $0.id, author: $0.author, url: $0.url) }
            .filter(\.hasValidID)
    }
}
