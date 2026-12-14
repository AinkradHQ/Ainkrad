import AinkradUI
import SwiftUI

// The small live pictures beside Settings' rows (the mockup's `figure.pv`): each follows its controls at once, by a fade
// and a short ease (150-250 ms), never a loop. Reduce Motion: fades only. They sit in a `CorePreviewWell`.

enum PreviewSize {
    static let swap = CorePreviewWell<EmptyView>.swap
    static let tile = CorePreviewTile.size
    static let desktop = Space.s8 * 2
    static let menuBar = Space.s3h
    static let banner = Space.s8 + Space.s1
}

// MARK: General

/// This Core: Core and this Mac, linked by a green line, and the Mac's name.
struct LinkPreview: View {
    let connected: Bool
    let mac: String

    var body: some View {
        HStack(spacing: 0) {
            CorePreviewTile(symbol: "server.rack")
            coreShape(1).fill(connected ? GlassInk.green : GlassInk.tertiary).frame(
                width: Space.s8 + Space.s4, height: 2)
            CorePreviewTile(symbol: "laptopcomputer")
        }
        HStack(spacing: Space.s1) {
            CorePreviewNote(
                connected ? "Connected ·" : "Not connected ·", dot: connected ? GlassInk.green : GlassInk.tertiary
            )
            CoreSwapText(mac).fontWeight(.semibold).foregroundStyle(GlassInk.secondary)
        }
        .coreFont(size: MacTextSize.meta)
    }
}

/// A sliver of the desktop: the wallpaper under a menu bar.
private struct MiniScreen<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        WallpaperView(nil, thumb: true)
            .frame(height: height)
            .overlay(alignment: .top) { content }
            .clipShape(coreShape(Radius.control))
    }
}

/// Startup: the menu bar, with Ainkrad's mark among its icons when it opens at login.
struct StartupPreview: View {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        MiniScreen(height: Space.s8 + Space.s4) {
            HStack(spacing: Space.s1h) {
                Spacer()
                // Ainkrad's mark joins the menu bar's icons while it opens at login.
                Image("AinkradMark").resizable().scaledToFit().frame(width: Space.s3, height: Space.s3)
                    .opacity(on ? 1 : 0).scaleEffect(on || reduce ? 1 : 0.6)
                ForEach(0..<3, id: \.self) { _ in
                    coreShape(2).fill(GlassInk.secondary).frame(width: Space.s2, height: Space.s1h)
                }
            }
            .padding(.horizontal, Space.s2)
            .frame(height: PreviewSize.menuBar + Space.half)
            .background(GlassInk.shade(0.32))
            .animation(Motion.out(Motion.ui), value: on)
        }
        CorePreviewNote(on ? "Opens when you log in" : "You open it yourself")
    }
}

/// A sample notification, sliding into the corner of a small desktop while its switch is on.
struct BannerPreview: View {
    struct Sample: Equatable {
        let title: String
        let line: String
        let tone: Tone
    }

    let sample: Sample
    let shown: Bool
    @Environment(\.corePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        MiniScreen(height: PreviewSize.desktop) {
            HStack(spacing: Space.s2) {
                StatusDot(color: palette.tone(sample.tone))
                VStack(alignment: .leading, spacing: 0) {
                    CoreSwapText(sample.title).coreFont(size: MacTextSize.meta, weight: .semibold)
                        .foregroundStyle(GlassInk.primary)
                    CoreSwapText(sample.line).coreFont(size: MacTextSize.micro).foregroundStyle(GlassInk.tertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(Space.s2)
            .coreFrame(radius: Radius.control)
            .padding(.leading, Space.s4)
            .padding([.top, .trailing], Space.s1h)
            .opacity(shown ? 1 : 0)
            .offset(x: shown || reduce ? 0 : Space.s4)
            .animation(Motion.out(Motion.ui), value: shown)
        }
    }
}

/// Updates: the version as a chip, and how it will be checked.
struct VersionPreview: View {
    let version: String
    let auto: Bool

    var body: some View {
        HStack(spacing: Space.s1h) {
            StatusDot(color: GlassInk.tertiary, size: Space.s1h)
            CoreSwapText(version)
        }
        .coreFont(size: MacTextSize.detail, weight: .medium)
        .foregroundStyle(GlassInk.primary)
        .padding(.horizontal, Space.s2)
        .frame(height: Space.s6)
        .background(GlassInk.well, in: coreShape(Radius.chip))
        CorePreviewNote(auto ? "Checks once a day" : "Checks when you ask")
    }
}

// MARK: Appearance

/// The Look card's mini desktop: a window over the wallpaper that re-themes, with the accent on its selection and
/// main button.
struct MiniDesktop: View {
    let theme: CoreTheme
    let accent: Color

    private var night: Bool { theme == .night }

    var body: some View {
        ZStack(alignment: .topLeading) {
            WallpaperView(nil, theme: .night, thumb: true)
            WallpaperView(nil, theme: .day, thumb: true).opacity(night ? 0 : 1)
            Rectangle().fill(night ? GlassInk.shade(0.28) : Color.white.opacity(0.45)).frame(height: Space.s2 + 1)
            window.padding(.leading, Space.s6).padding(.top, Space.s4 + 2)
        }
        .frame(width: Space.s8 * 5 + Space.s4, height: Space.s8 * 3)
        .clipShape(coreShape(Radius.control + 2))
        .animation(.easeOut(duration: Motion.ui), value: night)
        .animation(Motion.out(Motion.hover), value: accent)
    }

    /// The mockup's mini window: 128 × 66 with 5 pt bars.
    private enum Size {
        static let window = CGSize(width: Space.s8 * 4, height: Space.s8 * 2 + Space.half)
        static let bar = Space.s1 + 1
        static let light = Space.s1 + 1
        static let lights = Space.half + 1
        static let side = Space.s8 - Space.half
        static let lines: [CGFloat] = [
            Space.s8 * 2 - Space.s1, Space.s8 + Space.s3 + Space.half, Space.s8 + Space.s5 + Space.half,
        ]
        static let button = CGSize(width: Space.s5 + Space.half, height: Space.s2)
        static let tint = Color(red: 0.094, green: 0.102, blue: 0.122).opacity(0.72)
    }

    private var window: some View {
        let bar = night ? Color.white.opacity(0.16) : Color.black.opacity(0.12)
        return VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Size.lights) {
                ForEach([Color.red, .yellow, .green], id: \.self) {
                    coreShape(Size.light / 2).fill($0).frame(width: Size.light, height: Size.light)
                }
            }
            HStack(alignment: .top, spacing: Space.s2) {
                VStack(spacing: Space.s1) {
                    coreShape(Space.half).fill(accent).frame(height: Size.bar)
                    coreShape(Space.half).fill(bar).frame(height: Size.bar)
                    coreShape(Space.half).fill(bar).frame(height: Size.bar)
                }
                .frame(width: Size.side)
                VStack(alignment: .leading, spacing: Size.bar) {
                    ForEach(Size.lines.indices, id: \.self) { i in
                        coreShape(Space.half).fill(bar.opacity(i == 0 ? 1.6 : 1)).frame(
                            width: Size.lines[i], height: Size.bar)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                coreShape(Space.half + 1).fill(accent).frame(width: Size.button.width, height: Size.button.height)
            }
        }
        .padding(Space.s1h)
        .frame(width: Size.window.width, height: Size.window.height)
        .background(night ? Size.tint : Color.white.opacity(0.8))
        .clipShape(coreShape(Radius.control))
    }
}
