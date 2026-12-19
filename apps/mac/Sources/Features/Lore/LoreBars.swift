import AinkradUI
import SwiftUI

/// The page's top bar (the mockup's `.btop`): drawer, Back and Forward, `folder / note`, the save state, Outline ·
/// Linked · History, the ⌘K field and New Note. Narrower than 760 pt, the folder name, ⌘K's words and the word count go.
struct LoreTopBar: View {
    let compact: Bool
    /// ⌘K's field is shorter, so the breadcrumb keeps its words.
    var medium = false
    /// At 640, as the mockup: Back and Forward go, and the save state shows only when it needs you.
    var narrow = false
    let drawerButton: Bool
    @Environment(LoreModel.self) private var model

    var body: some View {
        HStack(spacing: Space.s2) {
            if drawerButton { LoreDrawerButton() }
            if !narrow {
                HStack(spacing: 0) {
                    CoreIconButton(symbol: "chevron.left", label: "Back" + LoreKey.back.help) { model.goBack() }
                        .disabled(!model.canGoBack)
                    CoreIconButton(symbol: "chevron.right", label: "Forward" + LoreKey.forward.help) {
                        model.goForward()
                    }
                    .disabled(!model.canGoForward)
                }
            }
            crumb
            if !narrow || model.save == .offline || model.save == .failed { LoreSaveStatus(words: !compact) }
            Spacer(minLength: Space.s2)
            panels
            LorePaletteButton(compact: compact, width: medium ? LoreLayout.fieldMedium : LoreLayout.field)
            NewNoteButton()
        }
        .frame(minHeight: MacSize.controlLg + Space.s3)
    }

    /// Outline · Linked · History: each toggles its slide-over and shows on while it is open.
    private var panels: some View {
        HStack(spacing: Space.half) {
            ForEach(LoreModel.Slide.allCases, id: \.self) { slide in
                CoreIconButton(symbol: slide.symbol, label: slide.help, selected: model.slide == slide) {
                    model.toggle(slide)
                }
                .disabled(model.currentID == nil)
            }
        }
        .padding(.trailing, Space.s1h)
    }

    private var crumb: some View {
        let crumb = model.crumb
        return HStack(spacing: Space.s1h) {
            Image(systemName: crumb.symbol).foregroundStyle(GlassInk.tertiary).accessibilityHidden(true)
            if !compact {
                Text(crumb.folder).foregroundStyle(GlassInk.secondary)
                Text("/").foregroundStyle(GlassInk.tertiary)
            }
            Text(crumb.title).fontWeight(.semibold).foregroundStyle(GlassInk.primary)
        }
        .coreFont(size: MacTextSize.body)
        .lineLimit(1)
        .layoutPriority(-1)
        .accessibilityElement(children: .combine)
    }
}

/// "Saved · 412 words", "Saving…", "Offline · saved on this Mac" (amber), "Couldn’t save" (red). Offline or failed,
/// a click tries again at once (Lore also tries every 30 seconds).
struct LoreSaveStatus: View {
    let words: Bool
    @Environment(LoreModel.self) private var model

    var body: some View {
        if model.save == .offline || model.save == .failed {
            Button {
                model.retry()
            } label: {
                status
            }
            .buttonStyle(.plain)
            .accessibilityHint("Try saving again now")
        } else {
            status
        }
    }

    private var status: some View {
        HStack(spacing: Space.s1h) {
            switch model.save {
            case .saved:
                Image(systemName: "arrow.triangle.2.circlepath").accessibilityHidden(true)
                Text(words ? "Saved · \(LoreWords.words(model.wordCount))" : "Saved")
            case .saving:
                Image(systemName: "arrow.triangle.2.circlepath").accessibilityHidden(true)
                Text("Saving…")
            case .offline:
                square(GlassInk.amber)
                Text("Offline · saved on this Mac").foregroundStyle(GlassInk.amberInk)
            case .failed:
                square(GlassInk.red)
                Text("Couldn’t save").foregroundStyle(GlassInk.redInk)
            }
        }
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.tertiary)
        .lineLimit(1)
        .fixedSize()
        .help(help)
        .accessibilityElement(children: .combine)
    }

    private func square(_ color: Color) -> some View {
        coreShape(2).fill(color).frame(width: Space.s2, height: Space.s2).accessibilityHidden(true)
    }

    private var help: String {
        switch model.save {
        case .offline:
            "Lore keeps every change on this Mac and sends it to Core when you are back online. Click to try now."
        case .failed: "Lore tries again every 30 seconds. Click to try now."
        default: "Saved in Core: on every Mac, the CLI and AI Sessions"
        }
    }
}

/// The drawer's button (⌘\), shown whenever the drawer is hidden or floating.
struct LoreDrawerButton: View {
    @Environment(LoreModel.self) private var model
    var body: some View {
        CoreIconButton(symbol: LoreSymbol.drawer, label: "Notes" + LoreKey.drawer.help, selected: model.drawerShown) {
            model.toggleDrawer()
        }
    }
}

/// "Go to a note or search ⌘K": looks like a field, opens ⌘K.
struct LorePaletteButton: View {
    let compact: Bool
    var width = LoreLayout.field
    @Environment(LoreModel.self) private var model

    var body: some View {
        Button {
            model.openPalette()
        } label: {
            HStack(spacing: Space.s2) {
                Image(systemName: "magnifyingglass").foregroundStyle(GlassInk.tertiary)
                if !compact {
                    Text("Go to a note or search").foregroundStyle(GlassInk.tertiary).lineLimit(1)
                    Spacer(minLength: Space.s1)
                }
                CoreKeycap("⌘K")
            }
            .coreFont(size: MacTextSize.body)
            .padding(.horizontal, Space.s2h)
            .frame(width: compact ? nil : width, height: MacSize.controlLg)
            .coreFieldSurface()
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(.plain)
        .help("Go to a note or search (⌘K)")
        .accessibilityLabel("Go to a note or search")
    }
}

/// "+ New Note ⌘N | ⌄": the templates in its menu, then Edit Templates….
struct NewNoteButton: View {
    @Environment(LoreModel.self) private var model

    var body: some View {
        CoreSplitButton(
            "New Note", symbol: "plus", kind: .create, size: .large, menu: menu, menuLabel: "New from a template"
        ) { model.newNote() }
        .environment(\.coreKeycap, "⌘N")
        .help("A blank note (⌘N)")
    }

    private var menu: [CoreDropdownItem] {
        [CoreDropdownItem("Blank Note", symbol: LoreSymbol.note, note: "⌘N") { model.newNote() }]
            + model.templates.map { template in
                CoreDropdownItem(
                    template.title, id: template.id,
                    symbol: template.title == LoreWords.daily ? LoreSymbol.today : LoreSymbol.template,
                    note: template.title == LoreWords.daily ? LoreKey.today.keys : nil
                ) { model.newNote(template: template.id) }
            }
            + [CoreDropdownItem("Edit Templates…", symbol: "pencil") { model.editTemplates() }]
    }
}

extension LoreModel.Slide {
    var title: String {
        switch self {
        case .outline: "Outline"
        case .linked: "Linked"
        case .history: "History"
        }
    }

    var symbol: String {
        switch self {
        case .outline: LoreSymbol.outline
        case .linked: LoreSymbol.linked
        case .history: LoreSymbol.history
        }
    }

    var help: String {
        switch self {
        case .outline: "Outline"
        case .linked: "Linked notes" + LoreKey.linked.help
        case .history: "History" + LoreKey.history.help
        }
    }
}
