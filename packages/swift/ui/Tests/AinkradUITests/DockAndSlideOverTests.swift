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

    /// The green create kind is its own fill; the prominent button stays the accent tile.
    @Test func aCreateButtonIsGreenAndTheProminentOneIsUnchanged() throws {
        let size = CGSize(width: 160, height: MacSize.controlLg)
        func button(_ kind: CoreButtonKind) -> some View {
            Button("New Note", systemImage: "plus") {}.buttonStyle(CoreButtonStyle(kind, size: .large))
        }
        let prominent = try png(button(.prominent), size: size)
        let create = try png(button(.create), size: size)
        #expect(prominent != create)
        #expect(
            prominent
                == (try png(
                    Button("New Note", systemImage: "plus") {}.buttonStyle(CoreButtonStyle(.prominent, size: .large)),
                    size: size)))
    }

    /// With nothing in it, a slide-over is its content alone; open, the panel takes its room beside it.
    @Test func aClosedSlideOverIsItsContent() throws {
        let size = CGSize(width: 600, height: 200)
        let bare = try png(Color.gray, size: size)
        let closed = try png(
            CoreSlideOver(id: String?.none, width: 200) {
                Color.gray
            } panel: {
                Text($0)
            }, size: size)
        #expect(bare == closed)
        let open = try png(
            CoreSlideOver(id: "a", width: 200) {
                Color.gray
            } panel: {
                Text($0)
            }, size: size)
        #expect(open != closed)
        // Compact, it lies over the content's bottom: the content keeps the whole width.
        let sheet = try png(
            CoreSlideOver(id: "a", compact: true, width: 200) {
                Color.gray
            } panel: {
                Text($0)
            }, size: size)
        #expect(sheet != open)
    }

    /// A palette row without a detail is the launcher's row; a matched line makes it taller and draws its marks.
    @Test func aCommandRowWithoutADetailIsTheLaunchersRow() throws {
        struct Row: View {
            let detail: String?
            @Namespace private var glide
            var body: some View {
                if let detail {
                    CoreCommandRow(
                        symbol: "doc", title: "Rollback runbook", detail: detail, marks: [5..<13], trailing: "Harbor",
                        on: true, glide: glide)
                } else {
                    CoreCommandRow(symbol: "doc", title: "Rollback runbook", on: true, glide: glide)
                }
            }
        }
        let size = CGSize(width: 400, height: CoreCommandRow.detailHeight)
        let plain = try png(Row(detail: nil), size: size)
        struct Glyph: View {
            let tile: Bool?
            @Namespace private var glide
            var body: some View {
                if let tile {
                    CoreCommandRow(symbol: "doc", title: "Rollback runbook", tile: tile, on: true, glide: glide)
                } else {
                    CoreCommandRow(symbol: "doc", title: "Rollback runbook", on: true, glide: glide)
                }
            }
        }
        #expect(plain == (try png(Glyph(tile: nil), size: size)))
        #expect(plain == (try png(Glyph(tile: true), size: size)))
        #expect(plain != (try png(Glyph(tile: false), size: size)))
        let hit = try png(Row(detail: "Roll back in under five minutes"), size: size)
        #expect(plain != hit)
        #expect(NSHostingView(rootView: Row(detail: nil)).fittingSize.height == CoreCommandRow.height)
        #expect(NSHostingView(rootView: Row(detail: "x")).fittingSize.height == CoreCommandRow.detailHeight)
        let marked = CoreCommandRow.marked("Roll back in", [5..<9, 40..<50])
        let lit = marked.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        #expect(lit.count == 1 && String(marked[lit.first!.range].characters) == "back")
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
