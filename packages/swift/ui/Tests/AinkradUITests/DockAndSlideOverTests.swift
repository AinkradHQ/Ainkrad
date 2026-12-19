import AppKit
import SwiftUI
import Testing

@testable import AinkradUI

/// The parts Lore added (a dock, a slide-over, a palette row with a matched line, a selected button) leave every other
/// caller as it was.
@MainActor
struct DockAndSlideOverTests {
    private func png<V: View>(_ view: V, size: CGSize) throws -> Data {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: .darkAqua)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    /// A button that isn't selected draws as before; selected, a plain one lights; a prominent one never changes.
    @Test func aSelectedButtonLightsOnlyWhenAsked() throws {
        let size = CGSize(width: 160, height: MacSize.controlMd)
        func button(_ kind: CoreButtonKind, _ selected: Bool? = nil) -> some View {
            Button("Outline", systemImage: "list.bullet") {}
                .buttonStyle(
                    selected.map { CoreButtonStyle(kind, size: .small, selected: $0) }
                        ?? CoreButtonStyle(kind, size: .small))
        }
        let plain = try png(button(.plain), size: size)
        #expect(plain == (try png(button(.plain, false), size: size)))
        #expect(plain != (try png(button(.plain, true), size: size)))
        let prominent = try png(button(.prominent), size: size)
        #expect(prominent == (try png(button(.prominent, true), size: size)))
    }

    /// The pixel 3 pt in from the left edge, halfway down, of a view at its own size: inside a button's fill, clear of
    /// its label.
    private func edgePixel<V: View>(_ view: V) throws -> NSColor {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.appearance = NSAppearance(named: .darkAqua)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width
        let color = try #require(rep.colorAt(x: Int(3 * scale), y: Int(host.bounds.height / 2 * scale)))
        return try #require(color.usingColorSpace(.sRGB))
    }

    /// The create kind fills with the house green (night: #33D973); the prominent button keeps the graphite accent.
    @Test func aCreateButtonIsGreenAndTheProminentOneIsNot() throws {
        func button(_ kind: CoreButtonKind) -> some View {
            Button("New Note", systemImage: "plus") {}.buttonStyle(CoreButtonStyle(kind, size: .large))
        }
        let green = try edgePixel(button(.create))
        #expect(green.greenComponent > 0.7 && green.redComponent < 0.35 && green.blueComponent < 0.55, "\(green)")
        let prominent = try edgePixel(button(.prominent))
        #expect(
            abs(prominent.redComponent - prominent.greenComponent) < 0.08, "the graphite tile is grey: \(prominent)")
    }

    /// Hosts' quick view before the move to `CoreSlideOver` (HostShelfView at 4bbef71): the same layout, drawn by hand.
    private struct OldQuickView: View {
        let id: String?
        let compact: Bool
        @Environment(\.accessibilityReduceMotion) private var reduce
        var body: some View {
            HStack(alignment: .top, spacing: Space.s4) {
                Color.gray
                if let id, !compact {
                    panel(id).frame(width: 200)
                        .padding([.top, .trailing, .bottom], Space.s4)
                        .transition(.coreSlideOver(from: .trailing, reduce: reduce))
                }
            }
            .overlay(alignment: .bottom) {
                if let id, compact {
                    panel(id).padding(Space.s4).transition(.coreSlideOver(from: .bottom, reduce: reduce))
                }
            }
        }
        private func panel(_ id: String) -> some View {
            ZStack { Text(id).id(id).transition(.opacity) }.coreIsland()
        }
    }

    /// The slide-over draws exactly what Hosts drew before it (closed, beside, and as a bottom sheet).
    @Test func aSlideOverDrawsWhatHostsDrewBefore() throws {
        let size = CGSize(width: 600, height: 200)
        for (id, compact) in [(String?.none, false), ("a", false), ("a", true)] {
            let old = try png(OldQuickView(id: id, compact: compact), size: size)
            let new = try png(
                CoreSlideOver(id: id, compact: compact, width: 200) {
                    Color.gray
                } panel: {
                    Text($0)
                }, size: size)
            #expect(old == new, "id \(id ?? "none"), compact \(compact)")
        }
        #expect(
            try png(Color.gray, size: size)
                == png(
                    CoreSlideOver(id: String?.none, width: 200) {
                        Color.gray
                    } panel: {
                        Text($0)
                    }, size: size))
    }

    /// The launcher's row before `CoreCommandRow` (LauncherView at 4bbef71), drawn by hand.
    private struct OldLauncherRow: View {
        let glide: Namespace.ID
        @Environment(\.corePalette) private var palette
        var body: some View {
            HStack(spacing: Space.s3) {
                IconTile("doc", hue: .accent, size: MacSize.controlLg - Space.s1, bounce: false)
                title.lineLimit(1)
                Spacer(minLength: Space.s2)
                CoreKeycap("⇧⌘O")
            }
            .foregroundStyle(GlassInk.primary)
            .padding(.horizontal, Space.s2)
            .frame(height: MacSize.controlLg + Space.s3)
            .background { CoreSelectionFill(selected: true, id: "selection", glide: glide) }
            .contentShape(coreShape(Radius.control))
        }
        private var title: some View {
            var text = AttributedString("Rollback runbook")
            for i in [0, 1] {
                let at = text.characters.index(text.startIndex, offsetBy: i)
                let range = at..<text.characters.index(after: at)
                text[range].inlinePresentationIntent = .stronglyEmphasized
                text[range].foregroundColor = palette.accent.ink
            }
            return Text(text).coreFont(size: MacTextSize.headline, weight: .medium)
        }
    }

    /// A palette row without a detail is the launcher's row; a matched line makes it taller and draws its marks.
    @Test func aCommandRowWithoutADetailIsTheLaunchersRow() throws {
        struct Pair: View {
            let old: Bool
            var detail: String?
            var tile = true
            @Namespace private var glide
            var body: some View {
                if old {
                    OldLauncherRow(glide: glide)
                } else if let detail {
                    CoreCommandRow(
                        symbol: "doc", title: "Rollback runbook", matched: [0, 1], detail: detail, marks: [5..<13],
                        trailing: "Harbor", key: "⇧⌘O", on: true, glide: glide)
                } else {
                    CoreCommandRow(
                        symbol: "doc", title: "Rollback runbook", matched: [0, 1], key: "⇧⌘O", tile: tile, on: true,
                        glide: glide)
                }
            }
        }
        let size = CGSize(width: 400, height: CoreCommandRow.height)
        let old = try png(Pair(old: true), size: size)
        #expect(old == (try png(Pair(old: false), size: size)), "the row draws as the launcher's did")
        #expect(old != (try png(Pair(old: false, tile: false), size: size)), "a plain glyph replaces the tile")
        let tall = CGSize(width: 400, height: CoreCommandRow.detailHeight)
        #expect(try png(Pair(old: false), size: tall) != png(Pair(old: false, detail: "Roll back"), size: tall))
        #expect(NSHostingView(rootView: Pair(old: false)).fittingSize.height == CoreCommandRow.height)
        #expect(
            NSHostingView(rootView: Pair(old: false, detail: "x")).fittingSize.height == CoreCommandRow.detailHeight)
        let marked = CoreCommandRow.marked("Roll back in", [5..<9, 40..<50])
        let lit = marked.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        #expect(lit.count == 1 && String(marked[lit.first!.range].characters) == "back")
        let link = CoreCommandRow.marked("See Harbor", [4..<10], style: .underline)
        #expect(link.runs.contains { $0.underlineStyle == .single && $0.backgroundColor == nil })
    }

    /// A dock is as wide as its controls, on one row.
    @Test func aDockHugsItsControls() throws {
        let dock = NSHostingView(
            rootView: CoreDock("Tools") {
                CoreIconButton(symbol: "bold", label: "Bold") {}
                CoreDockGap()
                CoreIconButton(symbol: "list.bullet", label: "List") {}
            })
        let size = dock.fittingSize
        #expect(size.height == MacSize.controlMd + Space.s1 * 2)
        #expect(size.width == MacSize.controlMd * 2 + Space.s3 + Space.s1 * 4)
    }
}
