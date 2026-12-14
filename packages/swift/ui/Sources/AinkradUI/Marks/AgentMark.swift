import SwiftUI

/// A provider's mark (Claude, OpenAI for Codex, Gemini, OpenCode, GitHub), drawn in the ink colour like a symbol: the
/// vector PDFs in `Resources/Marks` are drawn as template images (licences in `Marks/README.md`). Plain files rather than
/// an asset catalog: SwiftPM only copies a catalog on some toolchains (Xcode 26), so the marks wouldn't load in tests. An id without a mark falls back
/// to `fallback`, an SF Symbol.
public struct AgentMark: View {
    let id: String
    let fallback: String

    /// The asset each agent or provider id draws, by its Core id.
    static let assets = [
        "claude": "mark-claude", "codex": "mark-openai", "openai": "mark-openai", "gemini": "mark-gemini",
        "opencode": "mark-opencode", "github": "mark-github",
    ]

    public init(_ id: String, fallback: String = "key") {
        self.id = id
        self.fallback = fallback
    }

    /// The mark's vector image, as a template, loaded once per mark (macOS; iOS falls back to `fallback` for now).
    @MainActor static func image(_ id: String) -> Image? {
        #if os(macOS)
        guard let name = assets[id] else { return nil }
        if let cached = cache[name] { return Image(nsImage: cached) }
        guard
            let url = Bundle.module.url(forResource: name, withExtension: "pdf", subdirectory: "Marks")
                ?? Bundle.module.url(forResource: name, withExtension: "pdf"),
            let loaded = NSImage(contentsOf: url)
        else { return nil }
        loaded.isTemplate = true
        cache[name] = loaded
        return Image(nsImage: loaded)
        #else
        return nil
        #endif
    }

    #if os(macOS)
    @MainActor private static var cache: [String: NSImage] = [:]
    #endif

    /// Whether `id` has a mark of its own.
    public static func has(_ id: String) -> Bool { assets[id] != nil }

    public var body: some View {
        if let image = Self.image(id) {
            image.renderingMode(.template).resizable().scaledToFit().accessibilityHidden(true)
        } else {
            Image(systemName: fallback).resizable().scaledToFit().accessibilityHidden(true)
        }
    }
}

/// A provider's mark on the same quiet tile an `IconTile` draws, so the two sit side by side in a list.
public struct CoreMarkTile: View {
    let id: String
    let size: CGFloat
    let lit: Bool
    @Environment(\.corePalette) private var palette

    /// The glyph's share of the tile, as `IconTile` draws its symbol.
    static let glyph: CGFloat = 0.46
    /// Tiles bigger than this take the card radius; under `small` the chip radius.
    static let large: CGFloat = 40
    static let small: CGFloat = 24

    /// `lit`: drawn in the full ink (logged in); quiet otherwise.
    public init(_ id: String, size: CGFloat = 32, lit: Bool = true) {
        self.id = id
        self.size = size
        self.lit = lit
    }

    public var body: some View {
        AgentMark(id)
            .frame(width: size * Self.glyph, height: size * Self.glyph)
            .foregroundStyle(lit ? palette.ink(.slate) : GlassInk.tertiary)
            .frame(width: size, height: size)
            .background(
                GlassInk.well,
                in: coreShape(size > Self.large ? Radius.cardMac : size < Self.small ? Radius.chip : Radius.control)
            )
            .animation(Motion.out(Motion.hover), value: lit)
            .accessibilityHidden(true)
    }
}
