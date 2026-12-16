import AppKit
import SwiftUI
import Testing

@testable import AinkradUI

/// The options Terminals added to shared components keep every other caller as it was.
@MainActor
struct TerminalPartsTests {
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

    @Test func aFloatingNoticeSitsOnGlassAndTheDefaultStaysOnTheWell() throws {
        let size = CGSize(width: 320, height: 80)
        let well = try png(CoreNotice(symbol: "wifi.slash", title: "Offline", tone: .caution), size: size)
        let plainAgain = try png(
            CoreNotice(symbol: "wifi.slash", title: "Offline", tone: .caution, floating: false), size: size)
        let floating = try png(
            CoreNotice(symbol: "wifi.slash", title: "Offline", tone: .caution, floating: true), size: size)
        #expect(well == plainAgain && well != floating)
    }

    /// U-31: a state card inside an island can leave out its well; every other stays as it was.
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
}
