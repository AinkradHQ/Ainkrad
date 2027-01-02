import AinkradUI
import AppKit
import SwiftUI

/// Appearance → Wallpaper: Ainkrad's wallpapers and the person's own picture, then photos from Unsplash.
struct WallpaperTab: View {
    @Environment(Wallpapers.self) private var wallpapers
    @Environment(\.colorScheme) private var scheme

    private static let tileWidth: CGFloat = 132
    fileprivate static let tileImageHeight: CGFloat = 80

    var body: some View {
        VStack(spacing: Space.s4) {
            GlassSection(
                "Wallpaper", sub: "Behind every window. A wallpaper downloads the first time you pick it.",
                symbol: "photo", hue: .accent, index: 0
            ) {
                Text(chosenTitle).coreFont(size: MacTextSize.meta, weight: .semibold)
                    .foregroundStyle(GlassInk.secondary).contentTransition(.opacity)
            } content: {
                VStack(alignment: .leading, spacing: Space.s3) {
                    CoreTileGrid(minimum: Self.tileWidth) {
                        ChooseTile(action: choose)
                        if let picture = wallpapers.picture {
                            PictureTile(picture: picture, selected: wallpapers.choice == .picture) {
                                wallpapers.usePicture()
                            }
                        }
                        ForEach(Wallpapers.offered, id: \.self) { wall in
                            WallpaperTile(
                                wall: wall, theme: CoreTheme(scheme), selected: wallpapers.choice == .builtIn(wall),
                                badge: wallpapers.downloading == wall.rawValue
                                    ? .downloading : wallpapers.ready.contains(wall) ? nil : .notDownloaded
                            ) {
                                Task { await wallpapers.pick(wall) }
                            }
                        }
                    }
                    if let problem = wallpapers.problem { CoreFieldError(problem) }
                }
            }
            GlassSection(
                "From Unsplash", sub: "Photos free to use under the Unsplash License. Each downloads when you pick it.",
                symbol: "globe", hue: .accent, index: 1
            ) {
                if let photo = wallpapers.photo, wallpapers.choice == .photo {
                    Link("Photo by \(photo.author) on Unsplash", destination: photo.url)
                        .coreFont(size: MacTextSize.meta, weight: .semibold)
                }
            } content: {
                VStack(alignment: .leading, spacing: Space.s3) {
                    CoreTileGrid(minimum: Self.tileWidth) {
                        ForEach(wallpapers.photos) { photo in
                            PhotoTile(
                                photo: photo,
                                selected: wallpapers.choice == .photo && wallpapers.photo == photo,
                                downloading: wallpapers.downloading == photo.id
                            ) {
                                Task { await wallpapers.pick(photo) }
                            }
                        }
                    }
                    photoListFooter
                }
            }
        }
        // One download at a time: the other tiles wait for it.
        .disabled(wallpapers.downloading != nil)
        .task { if wallpapers.photos.isEmpty { await wallpapers.loadMorePhotos() } }
    }

    @ViewBuilder private var photoListFooter: some View {
        if wallpapers.photosFailed {
            HStack(spacing: Space.s2) {
                CoreFieldError("The photos couldn't load. Check the connection.")
                Button("Try again") { Task { await wallpapers.loadMorePhotos() } }
                    .buttonStyle(CoreButtonStyle(.secondary))
            }
        } else if wallpapers.photosLoading {
            ProgressView().controlSize(.small)
        } else if !wallpapers.photos.isEmpty {
            Button("Show more") { Task { await wallpapers.loadMorePhotos() } }
                .buttonStyle(CoreButtonStyle(.secondary))
        }
    }

    private var chosenTitle: String {
        switch wallpapers.choice {
        case .picture: "Your picture"
        case .photo: "Unsplash photo"
        case .builtIn(let wall): wall.title
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Wallpapers.pictureTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Use picture"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        wallpapers.choose(url)
    }
}

/// One wallpaper as a small picture over its name, with a badge while it is not on this Mac or is downloading.
private struct WallpaperTile: View {
    let wall: CoreWallpaper
    let theme: CoreTheme
    let selected: Bool
    let badge: TileBadge.Kind?
    let action: () -> Void

    var body: some View {
        TileButton(title: wall.title, selected: selected, badge: badge, action: action) {
            WallpaperView(wall, theme: theme, thumb: true)
        }
        .accessibilityLabel(
            badge == .notDownloaded ? "\(wall.title) wallpaper, downloads when picked" : "\(wall.title) wallpaper")
    }
}

/// One Unsplash photo, its preview loaded from Picsum, with the photographer's name.
private struct PhotoTile: View {
    let photo: OnlinePhoto
    let selected: Bool
    let downloading: Bool
    let action: () -> Void
    @Environment(Wallpapers.self) private var wallpapers
    @State private var preview: NSImage?
    @State private var failed = false

    var body: some View {
        TileButton(title: photo.author, selected: selected, badge: downloading ? .downloading : nil, action: action) {
            if let preview {
                Image(nsImage: preview).resizable().scaledToFill()
            } else {
                GlassInk.well.overlay {
                    if failed {
                        Image(systemName: "photo").coreFont(size: MacTextSize.title, weight: .medium)
                            .foregroundStyle(GlassInk.tertiary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
        }
        // Runs again when the tile comes back into view, so one that failed gets another go.
        .task(id: photo.id) {
            guard preview == nil else { return }
            failed = false
            preview = await wallpapers.thumbnail(photo.id)
            failed = preview == nil && !Task.isCancelled
        }
        .help("Photo by \(photo.author) on Unsplash")
        .accessibilityLabel("Photo by \(photo.author)")
    }
}

/// Asks for a picture of the person's own; it replaces the one before.
private struct ChooseTile: View {
    let action: () -> Void

    var body: some View {
        TileButton(title: "Choose a picture…", selected: false, action: action) {
            GlassInk.well.overlay {
                Image(systemName: "plus").coreFont(size: MacTextSize.title, weight: .medium)
                    .foregroundStyle(GlassInk.secondary)
            }
        }
        .accessibilityLabel("Choose a picture")
    }
}

/// The person's own picture, once chosen.
private struct PictureTile: View {
    let picture: NSImage
    let selected: Bool
    let action: () -> Void

    var body: some View {
        TileButton(title: "Your picture", selected: selected, action: action) {
            Image(nsImage: picture).resizable().scaledToFill()
        }
        .accessibilityLabel("Your picture")
    }
}

/// The corner mark on a picture tile: a spinner while it downloads, an arrow while it is not on this Mac yet.
private struct TileBadge: View {
    enum Kind { case downloading, notDownloaded }
    let kind: Kind

    var body: some View {
        Group {
            switch kind {
            case .downloading: ProgressView().controlSize(.small)
            case .notDownloaded:
                Image(systemName: "arrow.down.circle").coreFont(size: MacTextSize.body, weight: .semibold)
                    .foregroundStyle(.white)
                    .help("Downloads when picked")
            }
        }
        .padding(Space.s1)
        .background(.black.opacity(0.45), in: coreShape(Radius.chip))
        .padding(Space.s2)
    }
}

/// A picture tile's frame: the image, its edge (strong when chosen), an optional badge, and the name under it.
private struct TileButton<Content: View>: View {
    let title: String
    let selected: Bool
    var badge: TileBadge.Kind?
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Space.s2) {
                content
                    .frame(maxWidth: .infinity).frame(height: WallpaperTab.tileImageHeight)
                    .clipShape(coreShape(Radius.cardMac))
                    .overlay(alignment: .bottomTrailing) {
                        if let badge { TileBadge(kind: badge) }
                    }
                    .overlay {
                        coreShape(Radius.cardMac).strokeBorder(
                            GlassInk.primary.opacity(selected ? 0.7 : hover ? 0.3 : 0.1), lineWidth: selected ? 2 : 1)
                    }
                Text(title)
                    .coreFont(size: MacTextSize.meta, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? GlassInk.primary : GlassInk.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .animation(Motion.out(Motion.ui), value: selected)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
