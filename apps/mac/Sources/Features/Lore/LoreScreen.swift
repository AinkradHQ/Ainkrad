import AinkradUI
import AppKit
import SwiftUI

/// Lore (Ahmed, 2026-12-19, the approved mockup `Designs/rebuild/lore`, B · Page with the shelf as All Notes): one glass
/// page with today's note, ready to type; the notes drawer, ⌘K, the Outline · Linked · History slide-overs, All Notes
/// and Trash on demand. Its keys act only while its window has focus.
struct LoreScreen: View {
    @Environment(LoreModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        @Bindable var model = model
        GeometryReader { proxy in
            let width = LoreWidth(proxy.size.width)
            let pinned = model.drawerPinned && width != .narrow
            HStack(alignment: .top, spacing: Space.s3) {
                if pinned {
                    LoreDrawer(width: width).frame(width: width == .wide ? LoreLayout.drawer : LoreLayout.drawerMedium)
                        .transition(.opacity)
                }
                main(width, page: LoreLayout.pageWidth(proxy.size.width, pinned: pinned, width: width))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .topLeading) {
                if model.drawerShown && !pinned {
                    let margin = width == .narrow ? Space.s4 : Space.s6
                    LoreDrawer(width: width)
                        .frame(width: width == .narrow ? proxy.size.width - Space.s4 * 2 : LoreLayout.drawerFloating)
                        // Under the top bar, so the title never lies over the drawer's own button (2027-01-01 walk).
                        .padding(EdgeInsets(top: LoreLayout.topBar, leading: margin, bottom: margin, trailing: margin))
                        .transition(.coreSlideOver(from: .leading, reduce: reduce))
                }
            }
            .overlay {
                if model.paletteQuery != nil { LorePalette(width: width) }
            }
            .animation(Motion.calm(Motion.out(Motion.ui), reduce), value: model.drawerShown)
            .animation(Motion.modal(model.paletteQuery != nil, reduce), value: model.paletteQuery == nil)
            .animation(Motion.calm(Motion.out(Motion.ui), reduce), value: pinned)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .onChange(of: width == .narrow, initial: true) { model.narrow = width == .narrow }
        }
        .onAppear { model.start() }
        // Core back, or Lore back in front: what couldn't open before (today's note, a Core without Lore) is asked again.
        .onChange(of: model.source.reachable) { if model.source.reachable == true { model.recover() } }
        .onChange(of: focused) { if focused { model.recover() } }
        .onChange(of: model.source.notes.first { $0.id == model.currentID }?.version) { model.heardChange() }
        .onChange(of: model.source.notes.count + model.source.trash.count + model.source.folders.count) {
            model.reconcile()
        }
        .onKeyPress(.delete, phases: .down) { press in
            guard press.modifiers.held == .command, focused, !(NSApp.keyWindow?.firstResponder is NSText) else {
                return .ignored
            }
            // Only what is on screen: the selected card or row, or the page's note; never a note out of sight.
            guard let id = model.trashTarget else { return .ignored }
            model.trashNote(id)
            return .handled
        }
        .coreEscape(active: focused) { model.escape() }
        .coreModal(item: $model.sheet) { sheet in LoreSheetView(sheet: sheet) }
    }

    private var focused: Bool { shell.takesKeys(.lore) }

    @ViewBuilder private func main(_ width: LoreWidth, page: CGFloat) -> some View {
        if model.coreLacksLore {
            CoreStateCard(
                symbol: LoreSymbol.note, title: "This Core doesn’t have Lore yet",
                line: "Update Core, then reopen Lore.", primary: CoreAction("Retry") { model.retryLore() },
                framed: false
            )
            .frame(maxWidth: LoreLayout.emptyCard)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coreIsland()
        } else if model.place == .page, model.currentID == nil {
            // No note yet: today's is on its way, or Core can't be reached (it opens once Core is back).
            Group {
                if let failure = model.todayFailure {
                    let offline = failure == .unreachable
                    CoreStateCard(
                        symbol: offline ? "bolt.horizontal" : LoreSymbol.today,
                        title: offline ? "Unable to reach Core" : "Unable to open today’s note",
                        line: offline
                            ? "Your notes live in Core. Today’s note opens as soon as it’s back." : failure.line,
                        primary: CoreAction("Try Again") { model.openToday() }, framed: false
                    )
                    .frame(maxWidth: LoreLayout.emptyCard)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coreIsland()
        } else {
            place(width, page: page)
        }
    }

    @ViewBuilder private func place(_ width: LoreWidth, page: CGFloat) -> some View {
        switch model.place {
        case .page: LorePage(width: width, pageWidth: page).transition(.opacity)
        case .all: LoreShelf(width: width).transition(.opacity)
        case .trash: LoreTrash(width: width).transition(.opacity)
        }
    }
}

extension LoreModel {
    /// Esc closes the top layer: ⌘K, an unpinned drawer, a slide-over, History's diff, All Notes' search; while the page
    /// has the keyboard, it is the page's.
    func escape() -> Bool {
        // Typing in the page: Esc goes to it (an input method, the `/` menu, the `[[` picker close on it).
        if editorFocused, paletteQuery == nil { return false }
        if paletteQuery != nil {
            paletteQuery = nil
        } else if drawerShown, !drawerDocked {
            drawerShown = false
        } else if renamingFolder != nil {
            renamingFolder = nil
        } else if historyPick != nil {
            pickVersion(nil)
        } else if slide != nil {
            closeSlide()
        } else if place == .all, !shelfQuery.isEmpty {
            searchShelf("")
        } else {
            return false
        }
        return true
    }
}

/// How much room Lore has: 1400 and up is wide, under 1100 medium (the pinned drawer narrows), under 720 narrow (the
/// drawer and ⌘K lie over the window, the slide-over is a bottom sheet, the top bar drops Back and Forward).
enum LoreWidth: Equatable {
    case wide, medium, narrow

    init(_ width: CGFloat) {
        self = width < 720 ? .narrow : width < 1100 ? .medium : .wide
    }
}

/// Lore's sizes (the mockup's `.doc`, `.bdrawer`, `.bslide`, `.kpal`, `.cards`).
enum LoreLayout {
    /// The reading column.
    static let column: CGFloat = 680
    static let drawer: CGFloat = 280
    static let drawerMedium: CGFloat = 248
    static let drawerFloating: CGFloat = 300
    static let slide: CGFloat = 340
    static let slideMedium: CGFloat = 300
    /// The slide-over's height as a bottom sheet (640).
    static let sheet: CGFloat = 420
    static let palette: CGFloat = 620
    static let paletteList: CGFloat = 420
    static let field: CGFloat = 260
    static let card: CGFloat = 252
    static let cardHeight: CGFloat = 156
    /// The page narrower than this drops the folder name, ⌘K's words and the word count from the top bar.
    static let compactTop: CGFloat = 760
    /// Narrower than this, ⌘K's field is shorter, so the breadcrumb keeps its words.
    static let mediumTop: CGFloat = 1000
    static let fieldMedium: CGFloat = 200
    /// Narrower than this (the 640 layout), the top bar drops Back and Forward and a calm save state.
    static let narrowTop: CGFloat = 680

    /// The page's width in a window `window` wide: the window, less the pinned drawer and its gap.
    static func pageWidth(_ window: CGFloat, pinned: Bool, width: LoreWidth) -> CGFloat {
        guard pinned else { return window }
        return window - (width == .wide ? drawer : drawerMedium) - Space.s3
    }
    static let settingsSelect: CGFloat = 240
    static let row: CGFloat = 30
    /// The page's top bar with the space above it.
    static let topBar = Space.s2 + MacSize.controlLg + Space.s3
    /// An empty or no-match state card on All Notes.
    static let emptyCard: CGFloat = 520
    /// A note row inside an open folder starts here, under the folder's name.
    static let leaf: CGFloat = 44
}

/// Lore's own keys: the Note menu binds them (it acts only while Lore is in front).
enum LoreKey {
    case today, drawer, back, forward, linked, history, findAll

    var combo: KeyCombo {
        switch self {
        case .today: KeyCombo("t", [.command, .option])
        case .drawer: KeyCombo("\\")
        case .back: KeyCombo("[")
        case .forward: KeyCombo("]")
        case .linked: KeyCombo("l", [.command, .shift])
        case .history: KeyCombo("h", [.command, .option])
        case .findAll: KeyCombo("f", [.command, .option])
        }
    }

    var shortcut: KeyboardShortcut { combo.shortcut }
    var keys: String { combo.display }
    var help: String { " (\(keys))" }
}
