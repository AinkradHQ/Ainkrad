import AppKit
import SwiftUI
import Testing

@testable import AinkradUI

/// Options added to shared components (a destructive icon button, a floating notice, an unframed state card, a flash)
/// keep every other caller as it was; an icon label is the icon button's own look.
@MainActor
struct ComponentOptionsTests {
    private func png<V: View>(_ view: V, size: CGSize) throws -> Data {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: .darkAqua)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test func aDestructiveIconButtonLooksTheSameAtRest() throws {
        let size = CGSize(width: MacSize.controlMd, height: MacSize.controlMd)
        let plain = try png(CoreIconButton(symbol: "trash", label: "End") {}, size: size)
        let destructive = try png(CoreIconButton(symbol: "trash", label: "End", destructive: true) {}, size: size)
        #expect(plain == destructive)
    }

    @Test func anIconLabelHasTheIconButtonsSize() throws {
        let host = NSHostingView(rootView: CoreIconLabel("ellipsis"))
        #expect(host.fittingSize == CGSize(width: MacSize.controlMd, height: MacSize.controlMd))
    }

    /// One implementation: at rest the label draws exactly the button.
    @Test func anIconLabelDrawsTheIconButton() throws {
        let size = CGSize(width: MacSize.controlMd, height: MacSize.controlMd)
        let button = try png(CoreIconButton(symbol: "ellipsis", label: "More") {}, size: size)
        let label = try png(CoreIconLabel("ellipsis"), size: size)
        #expect(button == label)
    }

    @Test func aFloatingNoticeSitsOnGlassAndTheDefaultStaysOnTheWell() throws {
        let size = CGSize(width: 320, height: 80)
        let well = try png(CoreNotice(symbol: "wifi.slash", title: "Offline", tone: .caution), size: size)
        let plainAgain = try png(
            CoreNotice(symbol: "wifi.slash", title: "Offline", tone: .caution, floating: false), size: size)
        let floating = try png(
            CoreNotice(symbol: "wifi.slash", title: "Offline", tone: .caution, floating: true), size: size)
        #expect(well == plainAgain && well != floating)
    }

    /// A state card inside an island can leave out its well; every other stays as it was.
    @Test func anUnframedStateCardDropsOnlyItsWell() throws {
        let size = CGSize(width: 400, height: 200)
        func card(_ framed: Bool? = nil) -> some View {
            Group {
                if let framed {
                    CoreStateCard(symbol: "terminal", title: "No terminals yet", line: "Open a shell.", framed: framed)
                } else {
                    CoreStateCard(symbol: "terminal", title: "No terminals yet", line: "Open a shell.")
                }
            }
        }
        let plain = try png(card(), size: size)
        let framed = try png(card(true), size: size)
        let unframed = try png(card(false), size: size)
        #expect(plain == framed && plain != unframed)
    }

    @Test func aFlashWithNoTriggerDrawsNothing() throws {
        let size = CGSize(width: 60, height: 30)
        let bare = try png(Color.clear, size: size)
        let flashed = try png(Color.clear.coreFlash(Optional<Int>.none), size: size)
        #expect(bare == flashed)
    }

    /// A prefix ("ssh" before an address) is drawn only when asked for; every other field stays as it was.
    @Test func aTextFieldPrefixShowsOnlyWhenGiven() throws {
        let size = CGSize(width: 320, height: 48)
        let text = Binding.constant("deploy@web-1")
        let plain = try png(CoreTextField("", placeholder: "user@host", text: text, mono: true), size: size)
        let none = try png(CoreTextField("", placeholder: "user@host", text: text, mono: true, prefix: nil), size: size)
        let ssh = try png(
            CoreTextField("", placeholder: "user@host", text: text, mono: true, prefix: "ssh"), size: size)
        #expect(plain == none && plain != ssh)
    }

    /// A selection fill keeps the row's corner unless given another (a tile's).
    @Test func aSelectionFillKeepsTheRowCornerUnlessGivenOne() throws {
        struct Fill: View {
            let radius: CGFloat?
            @Namespace private var glide
            var body: some View {
                if let radius {
                    CoreSelectionFill(selected: true, id: "s", glide: glide, radius: radius)
                } else {
                    CoreSelectionFill(selected: true, id: "s", glide: glide)
                }
            }
        }
        let size = CGSize(width: 120, height: 60)
        let plain = try png(Fill(radius: nil), size: size)
        let row = try png(Fill(radius: Radius.control), size: size)
        let tile = try png(Fill(radius: Radius.pane), size: size)
        #expect(plain == row && plain != tile)
    }
}
