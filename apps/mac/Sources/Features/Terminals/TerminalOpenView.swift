import AinkradUI
import SwiftUI

/// A terminal open: the rail of every terminal on the left, the terminal (or a split of two) on the right. Hiding the
/// sidebar (⌃⌘S) and Focus (⇧⌘F) fold the rail and the header away; the well's text reflows once, after the resize
/// settles. Reduce Motion: fades only.
struct TerminalOpenView: View {
    let width: TerminalWidth
    @Environment(TerminalsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce

    /// The well a terminal gets on a screen of this size: what the layout below leaves it. Keep the two in step.
    static func wellSize(screen: CGSize, focus: Bool, rail: Bool, split: Bool) -> CGSize {
        let whole = islandSize(screen: screen, focus: focus, rail: rail)
        guard split else { return whole }
        // Two panes side by side, each under its head (`TerminalPane`).
        return CGSize(
            width: (whole.width - (focus ? Space.s1h : Space.s2)) / 2,
            height: whole.height - (focus ? 0 : MacSize.controlMd + Space.s1h))
    }

    private static func islandSize(screen: CGSize, focus: Bool, rail: Bool) -> CGSize {
        if focus { return CGSize(width: screen.width - Space.s1h * 2, height: screen.height - Space.s1h * 2) }
        let width = TerminalWidth(screen.width)
        let railRoom =
            rail && width != .narrow
            ? (width == .wide ? TerminalMetrics.rail : TerminalMetrics.railMedium) + Space.s3 : 0
        return CGSize(
            width: screen.width - Space.s4 * 2 - railRoom - Space.s3 * 2,
            height: screen.height - Space.s4 * 2 - Space.s2 - TerminalMetrics.header - Space.s2 - Space.s3)
    }

    var body: some View {
        let showsRail = !model.railHidden && !model.focus && width != .narrow
        HStack(spacing: Space.s3) {
            if showsRail {
                TerminalRail()
                    .frame(width: width == .wide ? TerminalMetrics.rail : TerminalMetrics.railMedium)
                    .coreIsland()
                    .transition(.opacity.combined(with: .offset(x: coreMove(reduce, -Space.s4))))
            }
            TerminalIsland(width: width)
        }
        .padding(model.focus ? Space.s1h : Space.s4)
        // A layout change: under Reduce Motion it shows at once.
        .coreLayoutAnimation(Motion.out(Motion.ui), value: showsRail)
        .coreLayoutAnimation(Motion.out(Motion.ui), value: model.focus)
    }
}

/// The rail: every terminal still grouped by machine, with its last line, its bell and ⌘1…⌘9.
struct TerminalRail: View {
    @Environment(TerminalsModel.self) private var model
    @Namespace private var glide

    var body: some View {
        let order = model.order
        let numbers = Dictionary(order.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first })
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s1) {
                CoreIconButton(symbol: "chevron.left", label: "Show all terminals as a list" + TerminalKey.back.help) {
                    model.back()
                }
                Text("Terminals").coreFont(size: MacTextSize.body, weight: .semibold)
                Text("\(order.count)").coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                Spacer(minLength: 0)
                CoreIconButton(
                    symbol: "plus",
                    label: "New terminal on \(model.quickMachine?.name ?? "a machine")\(Keys.of(.newTerminal))"
                ) { model.quickOpen() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(TerminalList.groups(model.listed, machines: model.machines)) { group in
                        GroupHead(group: group, adds: false).padding(.top, Space.s2)
                        ForEach(group.terminals) { t in
                            RailRow(item: t, number: numbers[t.id], offline: !group.machine.online, glide: glide)
                                .transition(.opacity)
                        }
                    }
                }
                .coreLayoutAnimation(Motion.out(Motion.ui), value: order.map(\.id))
            }
            .scrollIndicators(.never)
        }
        .padding(Space.s2)
    }
}

private struct RailRow: View {
    let item: TerminalItem
    let number: Int?
    let offline: Bool
    let glide: Namespace.ID
    @Environment(TerminalsModel.self) private var model
    @State private var hover = false

    var body: some View {
        let look = model.look(item)
        // The pane with the keys is selected; in a split, the other pane's row shows the quieter hover fill.
        let on = item.id == model.current?.id
        let other = !on && (item.id == model.openID || item.id == model.splitID)
        let bell = look.tone == .bell
        Button {
            model.show(item.id)
        } label: {
            VStack(alignment: .leading, spacing: Space.half) {
                HStack(spacing: Space.s2) {
                    StatusDot(color: look.color)
                    Text(item.title).coreFont(
                        size: MacTextSize.body, weight: on || bell ? .semibold : .medium
                    )
                    .foregroundStyle(GlassInk.primary).lineLimit(1)
                    Spacer(minLength: 0)
                    if let number, number <= 9 {
                        Text("⌘\(number)").coreFont(size: MacTextSize.meta).monospacedDigit()
                            .foregroundStyle(GlassInk.tertiary)
                    }
                }
                // A bell or a state other than running says so here, as in the list ("Bell rang · 2 min ago",
                // "Paused"); a running terminal says what it uses.
                Group {
                    if look.tone == .live, !offline {
                        TerminalUsageText(usage: model.usage(item.id))
                    } else {
                        Text(look.word).coreFont(size: MacTextSize.meta, weight: bell ? .semibold : .regular)
                            .foregroundStyle(look.ink).lineLimit(1)
                    }
                }
                .frame(minHeight: MacTextSize.meta + Space.s1, alignment: .leading)
                .padding(.leading, Space.s6)
            }
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                CoreSelectionFill(selected: on, hover: hover || other, id: "terminals.rail", glide: glide)
            }
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .opacity(offline || item.state == .machineOffline ? Fade.faded : 1)
        .coreFlash(model.flashes[item.id])
        .help("\(item.title) · \(item.folder.label)")
        .coreContextMenu { TerminalMenus.row(item, model: model) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(look.word)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The terminal's pane: its header, then its well, or two panes side by side.
private struct TerminalIsland: View {
    let width: TerminalWidth
    @Environment(TerminalsModel.self) private var model

    var body: some View {
        CorePaneChrome(title: title, sub: model.current?.folder.label) {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let current = model.current, !model.focus {
                TerminalHeader(item: current, width: width)
                    .transition(.opacity)
            }
            if let open = model.item(model.openID) {
                if let split = model.item(model.splitID), !model.narrow {
                    HStack(spacing: model.focus ? Space.s1h : Space.s2) {
                        TerminalPane(item: open)
                        TerminalPane(item: split)
                    }
                } else {
                    TerminalWell(item: open)
                }
            }
        }
        .padding(.horizontal, model.focus ? 0 : Space.s3)
        .padding(.bottom, model.focus ? 0 : Space.s3)
        .padding(.top, model.focus ? 0 : Space.s2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The pane every app's pane is; one structure in and out of Focus (a branch would rebuild the terminal's
        // AppKit view), so Focus only drops the pane's fill.
        .preference(key: PaneLookKey.self, value: model.focus ? .own : .inherit)
    }

    private var title: String { model.current?.title ?? "Terminal" }
}

/// The header, one quiet line (Ahmed, 2026-12-16: minimal, icons and keys): the sidebar toggle, the state's square,
/// the name (double-click renames), a state word only when it isn't plain Running, where it runs; then icon-only
/// actions, each with its key in its help: the running command, Focus, Split, Detach, End… and the rest under •••.
struct TerminalHeader: View {
    let item: TerminalItem
    let width: TerminalWidth
    @Environment(TerminalsModel.self) private var model
    @State private var newName = ""
    @FocusState private var naming: Bool

    var body: some View {
        let look = model.look(item)
        HStack(spacing: Space.s2) {
            if width == .narrow {
                CoreIconButton(symbol: "chevron.left", label: "Show all terminals" + TerminalKey.back.help) {
                    model.back()
                }
            } else {
                CoreIconButton(
                    symbol: "sidebar.left",
                    label: model.sidebarTitle + TerminalKey.sidebar.help,
                    selected: !(model.railHidden || model.focus)
                ) { model.toggleRail() }
            }
            StatusDot(color: look.color)
            name
            if let word = stateWord(look) {
                Text(word).coreFont(size: MacTextSize.detail, weight: .medium).foregroundStyle(look.ink)
                    .lineLimit(1).fixedSize()
            }
            // Where it runs, only as much as fits whole: all of it, else the folder, else nothing (the name and
            // the actions come first, at 640 and 900 too).
            ViewThatFits(in: .horizontal) {
                placeText(place)
                if !titleHasFolder { placeText(item.folder.label) }
                Color.clear.frame(width: 0, height: 0)
            }
            .layoutPriority(-1)
            Spacer(minLength: Space.s2)
            actions
        }
        .frame(height: TerminalMetrics.header)
        .padding(.leading, width == .narrow ? 0 : Space.s1)
        .padding(.bottom, Space.s2)
    }

    private func placeText(_ text: String) -> some View {
        Text(text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary).lineLimit(1).fixedSize()
            .help(place)
    }

    /// The words beside the name: none for a plain running terminal.
    private func stateWord(_ look: TerminalLook) -> String? {
        if model.link(cached: item.id)?.state == .reconnecting { return "Reconnecting…" }
        return look.tone == .live ? nil : look.word
    }

    /// A shell's own title ("ubuntu@box: ~") already ends with the folder: the place line leaves it out.
    private var titleHasFolder: Bool { item.title.hasSuffix(item.folder.label) }

    /// "studio-mac · ~", with the branch when there is room.
    private var place: String {
        var parts = [model.machine(item.machineID)?.name ?? "Machine"]
        if !titleHasFolder { parts.append(item.folder.label) }
        if let branch = item.branch, width == .wide { parts.append(branch) }
        return parts.joined(separator: " · ")
    }

    private var actions: some View {
        HStack(spacing: Space.s1) {
            if width == .narrow {
                CoreDropdown(items: TerminalMenus.switcher(model: model)) { CoreIconLabel("list.bullet") }
                    .help("Switch terminal" + TerminalKey.next.help)
                    .accessibilityLabel("Switch terminal")
            }
            if item.state.isRunning {
                CoreDropdown(items: TerminalMenus.command(item, model: model)) {
                    CoreIconLabel(model.isPaused(item.id) ? "play.circle" : "stop.circle")
                }
                .help("Stop, pause or force quit what runs in it (⌃C, ⌃Z)")
                .accessibilityLabel("Running command")
                CoreIconButton(
                    symbol: "arrow.up.left.and.arrow.down.right",
                    label: model.focusTitle + TerminalKey.focus.help, selected: model.focus
                ) { model.toggleFocus() }
                if width != .narrow {
                    CoreIconButton(
                        symbol: "rectangle.split.2x1",
                        label: model.splitTitle + TerminalKey.split.help,
                        selected: model.splitID != nil
                    ) { model.toggleSplit() }
                }
                CoreIconButton(symbol: "eject", label: "Detach; it keeps running" + Keys.of(.closeWindow)) {
                    model.detach(item.id)
                }
                CoreIconButton(symbol: "trash", label: "End this terminal…" + TerminalKey.end.help, destructive: true) {
                    model.askEnd(item.id)
                }
            }
            CoreDropdown(items: TerminalMenus.more(item, model: model)) { CoreIconLabel("ellipsis") }
                .help("More")
                .accessibilityLabel("More")
        }
        .fixedSize()
    }

    @ViewBuilder private var name: some View {
        if model.renaming == item.id {
            TextField("Terminal name", text: $newName)
                .textFieldStyle(.plain)
                .coreFont(size: MacTextSize.body, weight: .semibold)
                .padding(.horizontal, Space.s2)
                .frame(width: TerminalMetrics.renameField, height: MacSize.controlMd)
                .coreFieldSurface(focused: naming)
                .focused($naming)
                .onSubmit { model.rename(item.id, to: newName) }
                .onExitCommand { model.renaming = nil }
                .onAppear {
                    newName = item.title
                    naming = true
                }
                .onChange(of: naming) { _, now in
                    if !now, model.renaming == item.id { model.rename(item.id, to: newName) }
                }
                .accessibilityLabel("Terminal name")
        } else {
            Text(item.title).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                .help("\(item.title). Double-click to rename.")
                .onTapGesture(count: 2) { model.renaming = item.id }
                .accessibilityAddTraits(.isHeader)
                .accessibilityAction(named: "Rename") { model.renaming = item.id }
        }
    }
}

/// One pane of a split: a thin head (click to focus it, × closes the pane), then the well. The other pane's text dims.
private struct TerminalPane: View {
    let item: TerminalItem
    @Environment(TerminalsModel.self) private var model

    var body: some View {
        let on = model.paneID == item.id
        // In Focus only the terminal shows, even on hover: the head comes back when Focus ends.
        VStack(alignment: .leading, spacing: model.focus ? 0 : Space.s1h) {
            if !model.focus { head(on: on) }
            TerminalWell(item: item, dimmed: !on)
        }
        .simultaneousGesture(TapGesture().onEnded { model.paneID = item.id })
    }

    private func head(on: Bool) -> some View {
        let machine = model.machine(item.machineID)?.name ?? ""
        return HStack(spacing: Space.s2) {
            StatusDot(color: model.look(item).color)
            Text(item.title).fontWeight(.semibold).foregroundStyle(on ? GlassInk.primary : GlassInk.secondary)
            Text("\(machine) · \(item.folder.label)").foregroundStyle(GlassInk.tertiary).lineLimit(1)
            Spacer(minLength: 0)
            CoreIconButton(symbol: "xmark", label: "Close this pane; it keeps running") {
                model.closePane(item.id)
            }
        }
        .coreFont(size: MacTextSize.detail)
        .padding(.leading, Space.s2)
        .frame(height: MacSize.controlMd)
        .contentShape(Rectangle())
    }
}
