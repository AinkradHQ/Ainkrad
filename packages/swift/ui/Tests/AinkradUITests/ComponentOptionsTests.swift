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

    /// A button label is the button itself: without its chevron it draws exactly the button; the chevron adds to it.
    @Test func aButtonLabelDrawsTheButton() throws {
        let size = CGSize(width: 200, height: MacSize.controlMd)
        let button = try png(
            Button("Add", systemImage: "plus") {}.buttonStyle(CoreButtonStyle(.secondary, size: .small)), size: size)
        let label = try png(CoreButtonLabel("Add", symbol: "plus", chevron: false), size: size)
        let menu = try png(CoreButtonLabel("Add", symbol: "plus"), size: size)
        #expect(button == label && label != menu)
    }

    /// A footer's actions are enabled unless one says otherwise; only the one that does is greyed out.
    @Test func aFooterActionIsEnabledUnlessSaidOtherwise() throws {
        let size = CGSize(width: 360, height: 44)
        func footer(_ enabled: Bool? = nil) -> some View {
            CoreDialogFooter(
                cancel: CoreAction("Cancel") {},
                primary: enabled.map { CoreAction("Add Host", enabled: $0) {} } ?? CoreAction("Add Host") {})
        }
        let plain = try png(footer(), size: size)
        let enabled = try png(footer(true), size: size)
        let disabled = try png(footer(false), size: size)
        #expect(plain == enabled && plain != disabled)
    }

    /// A shared island: without an accessory it draws as with an empty one; matched with no namespace it is the island.
    @Test func anIslandWithoutAccessoryAndAPlainMatchedIslandLookAsBefore() throws {
        let size = CGSize(width: 300, height: 160)
        let plain = try png(CoreIsland("Notes", fill: false) { CoreIslandNote("None yet.") }, size: size)
        let empty = try png(
            CoreIsland("Notes", fill: false) {
                EmptyView()
            } content: {
                CoreIslandNote("None yet.")
            }, size: size)
        #expect(plain == empty)
        // Without a symbol (every Projects island) it draws as before; a symbol adds its glyph.
        let none = try png(CoreIsland("Notes", symbol: nil, fill: false) { CoreIslandNote("None yet.") }, size: size)
        let glyph = try png(
            CoreIsland("Notes", symbol: "pencil", fill: false) { CoreIslandNote("None yet.") }, size: size)
        #expect(plain == none && plain != glyph)
        let island = try png(Text("db").padding(Space.s4).coreIsland(), size: size)
        let matched = try png(Text("db").padding(Space.s4).coreIsland(matching: "h", in: nil), size: size)
        #expect(island == matched)
    }

    /// A toggle chip shows whether it is on; the removable chip keeps its own look.
    @Test func aToggleChipShowsOnAndOff() throws {
        let size = CGSize(width: 160, height: 40)
        let on = try png(CoreTokenChip("Harbor", on: true) {}, size: size)
        let off = try png(CoreTokenChip("Harbor", on: false) {}, size: size)
        let removable = try png(CoreTokenChip("Harbor") {}, size: size)
        #expect(on != off && off != removable)
    }

    /// Each layout draws its own way, the default is the wrapping one, and `copies: false` draws no Copy.
    @Test func aCommandDrawsItsLayoutAndCopyOnlyWhenAsked() throws {
        let size = CGSize(width: 220, height: 60)
        let line = "ssh -J ubuntu@bastion.lab -p 2222 deploy@web-3.example.dev"
        let plain = try png(CoreCommand(line), size: size)
        #expect(plain == (try png(CoreCommand(line, layout: .wraps), size: size)))
        let scrolls = try png(CoreCommand(line, layout: .scrolls), size: size)
        let cut = try png(CoreCommand(line, layout: .truncates), size: size)
        #expect(plain != scrolls && scrolls != cut)
        // Without Copy the well is only as wide as its text: the button's width is gone.
        let bare = NSHostingView(rootView: CoreCommand("ls", layout: .truncates, copies: false)).fittingSize.width
        let full = NSHostingView(rootView: CoreCommand("ls", layout: .truncates)).fittingSize.width
        #expect(bare + Space.s8 < full)
    }

    /// Turning autocorrection off changes nothing drawn: this guards only the look (that ssh keys and commands are not
    /// corrected is the system's, and is not checked here).
    @Test func aTextAreaLooksTheSameWithAutocorrectionOff() throws {
        let size = CGSize(width: 300, height: 100)
        let text = Binding.constant("-----BEGIN OPENSSH PRIVATE KEY-----")
        let plain = try png(CoreTextArea(nil, placeholder: "Key", text: text, design: .monospaced), size: size)
        let off = try png(
            CoreTextArea(nil, placeholder: "Key", text: text, design: .monospaced, autocorrects: false), size: size)
        #expect(plain == off)
    }

    /// A tile grid fits as many as it can unless told how many columns; the count is the one the width allows.
    @Test func aTileGridFitsColumnsUnlessTold() throws {
        let size = CGSize(width: 400, height: 120)
        func tiles(_ columns: Int?) -> some View {
            CoreTileGrid(minimum: 100, columns: columns) { ForEach(0..<4) { _ in Color.gray.frame(height: 40) } }
        }
        let plain = try png(
            CoreTileGrid(minimum: 100) { ForEach(0..<4) { _ in Color.gray.frame(height: 40) } }, size: size)
        #expect(plain == (try png(tiles(nil), size: size)))
        #expect(plain != (try png(tiles(2), size: size)))
        #expect(coreTileColumns(fitting: 1000, minimum: 280) == 3)
        #expect(coreTileColumns(fitting: 100, minimum: 280) == 1)
        // Too many columns for the width never makes the grid wider than it was given.
        let host = NSHostingView(rootView: tiles(6).frame(width: 400))
        #expect(host.fittingSize.width <= 400)
        let free = NSHostingController(rootView: tiles(6))
        #expect(free.sizeThatFits(in: CGSize(width: 400, height: 1000)).width <= 400)
    }

    /// A step's command opened in a wide conversation kept that width when a side panel made the column narrower,
    /// and pushed the conversation off its edge (2027-01-02 walk).
    @Test func aWrappingDiffGetsNarrowerWithItsColumn() async throws {
        let host = NSHostingView(rootView: CoreDiffView([DiffLine(.kept, "ls")], wraps: true))
        host.frame = CGRect(x: 0, y: 0, width: 600, height: 80)
        host.layoutSubtreeIfNeeded()
        // The width it reads of itself lands a turn later.
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width < 600)
    }

    /// What was typed keeps the primary ink inside a sheet's secondary tint; only the placeholder is quiet.
    @Test func aTypedValueKeepsThePrimaryInkWhateverSurroundsIt() throws {
        let size = CGSize(width: 300, height: 48)
        let value = Binding.constant("Claude · work")
        let alone = try png(CoreTextField("", placeholder: "Work account", text: value), size: size)
        let tinted = try png(
            CoreTextField("", placeholder: "Work account", text: value).foregroundStyle(GlassInk.secondary), size: size)
        #expect(alone == tinted)
        let empty = try png(CoreTextField("", placeholder: "Work account", text: .constant("")), size: size)
        #expect(empty != alone)
    }

    /// A tile fills the height it is offered only when asked; every other stays its own height.
    @Test func aTileFillsItsHeightOnlyWhenAsked() throws {
        struct Pair: View {
            let fills: Bool?
            var body: some View {
                HStack(alignment: .top) {
                    tile("key", "A key on this Mac, or one kept in Ainkrad, for the hosts that use it")
                    tile("password", "At the prompt")
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            func tile(_ name: String, _ detail: String) -> some View {
                Group {
                    if let fills {
                        ScopeTile(
                            symbol: "key", name: name, detail: detail, hue: .accent, on: false, fillsHeight: fills)
                    } else {
                        ScopeTile(symbol: "key", name: name, detail: detail, hue: .accent, on: false)
                    }
                }
            }
        }
        let size = CGSize(width: 360, height: 120)
        let plain = try png(Pair(fills: nil), size: size)
        #expect(plain == (try png(Pair(fills: false), size: size)))
        #expect(plain != (try png(Pair(fills: true), size: size)))
    }
}
