import AinkradUI
import SwiftUI

/// A terminal open: the rail of every terminal on the left, the terminal (or a split of two) on the right. Hiding the
/// sidebar (⌃⌘S) and Focus (⇧⌘F) fold the rail and the header away; the well's text reflows once, after the resize
/// settles. Reduce Motion: fades only.
struct TerminalOpenView: View {
    let width: TerminalWidth
    @Environment(TerminalsModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce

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
        .coreAnimation(Motion.out(Motion.ui), value: showsRail)
        .coreAnimation(Motion.out(Motion.ui), value: model.focus)
    }
}

/// The rail: every terminal still grouped by machine, with its last line, its bell and ⌘1…⌘9.
struct TerminalRail: View {
    @Environment(TerminalsModel.self) private var model

    var body: some View {
        let order = model.order
        let numbers = Dictionary(order.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first })
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s1) {
                CoreIconButton(symbol: "chevron.left", label: "Show all terminals as a list (⌘[)") { model.back() }
                Text("Terminals").coreFont(size: MacTextSize.body, weight: .semibold)
                Text("\(order.count)").coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                Spacer(minLength: 0)
                CoreIconButton(
                    symbol: "plus", label: "New terminal on \(model.quickMachine?.name ?? "a machine") (⌘T)"
                ) { model.quickOpen() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(TerminalList.groups(model.items, machines: model.machines)) { group in
                        HStack(spacing: Space.s1) {
                            Text(group.machine.name).foregroundStyle(GlassInk.secondary).fontWeight(.semibold)
                            if !group.machine.online { Text("· offline").foregroundStyle(GlassInk.tertiary) }
                        }
                        .coreFont(size: MacTextSize.detail)
                        .padding(.horizontal, Space.s2)
                        .padding(.top, Space.s3)
                        .padding(.bottom, Space.s1)
                        ForEach(group.terminals) { t in
                            RailRow(item: t, number: numbers[t.id], offline: !group.machine.online)
                        }
                    }
                }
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
    @Environment(TerminalsModel.self) private var model

    var body: some View {
        let look = model.look(item)
        let on = item.id == model.openID || item.id == model.splitID
        Button {
            model.show(item.id)
        } label: {
            VStack(alignment: .leading, spacing: Space.half) {
                HStack(spacing: Space.s2) {
                    TerminalSquare(look: look)
                    Text(item.title).coreFont(
                        size: MacTextSize.body, weight: on || look.tone == .bell ? .semibold : .medium
                    )
                    .foregroundStyle(GlassInk.primary).lineLimit(1)
                    Spacer(minLength: 0)
                    if let number, number <= 9 {
                        Text("⌘\(number)").coreFont(size: MacTextSize.meta).monospacedDigit()
                            .foregroundStyle(GlassInk.tertiary)
                    }
                }
                CoreSwapText(item.lastLine.isEmpty ? " " : item.lastLine)
                    .font(.system(size: MacTextSize.meta, design: .monospaced))
                    .foregroundStyle(look.tone == .amber ? GlassInk.amberInk : GlassInk.tertiary)
                    .padding(.leading, Space.s6)
            }
            .padding(Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? GlassInk.selection : .clear, in: coreShape(Radius.control))
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(CoreQuietPressStyle(hoverFill: !on))
        .opacity(offline || item.state == .machineOffline ? 0.5 : 1)
        .bellFlash(model.bells[item.id])
        .help("\(item.title) · \(item.folder.label)")
        .coreContextMenu { TerminalMenus.row(item, model: model) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(look.word)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The terminal's island: its header, then its well, or two panes side by side.
private struct TerminalIsland: View {
    let width: TerminalWidth
    @Environment(TerminalsModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let current = model.current, !model.focus {
                TerminalHeader(item: current, width: width)
                    .transition(.opacity)
            }
            if let open = model.item(model.openID) {
                if let split = model.item(model.splitID) {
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
        .modifier(IslandUnlessFocus(focus: model.focus))
    }
}

/// Glass around the terminal, except in Focus, where only the terminal shows.
private struct IslandUnlessFocus: ViewModifier {
    let focus: Bool
    func body(content: Content) -> some View {
        if focus { content } else { content.coreIsland() }
    }
}

/// The header: hide the sidebar, the name (double-click renames) and its state, where it runs, and its actions.
struct TerminalHeader: View {
    let item: TerminalItem
    let width: TerminalWidth
    @Environment(TerminalsModel.self) private var model
    @State private var newName = ""
    @FocusState private var naming: Bool

    var body: some View {
        let running = item.state.isRunning
        HStack(spacing: Space.s3) {
            if width == .narrow {
                CoreIconButton(symbol: "chevron.left", label: "All terminals (⌘[)") { model.back() }
            } else {
                CoreIconButton(
                    symbol: "sidebar.left",
                    label: model.railHidden || model.focus ? "Show the sidebar (⌃⌘S)" : "Hide the sidebar (⌃⌘S)",
                    selected: !(model.railHidden || model.focus)
                ) { model.toggleRail() }
            }
            VStack(alignment: .leading, spacing: Space.s1) {
                HStack(spacing: Space.s3) {
                    name
                    if width != .narrow { TerminalStateWord(look: model.look(item)).fixedSize() }
                }
                facts
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Space.s1h) {
                if width == .narrow {
                    CoreDropdown(items: TerminalMenus.switcher(model: model)) {
                        Image(systemName: "list.bullet").frame(width: MacSize.controlMd, height: MacSize.controlMd)
                    }
                    .help("Switch terminal (⌃Tab)")
                }
                if running {
                    CoreDropdown(items: TerminalMenus.command(item, model: model)) {
                        HStack(spacing: Space.s2) {
                            if model.paused.contains(item.id) {
                                Image(systemName: "pause.fill").foregroundStyle(GlassInk.amber)
                            } else {
                                StatusDot(color: GlassInk.live)
                            }
                            Text("Running command…")
                            Image(systemName: "chevron.down").coreFont(size: MacTextSize.micro, weight: .semibold)
                                .foregroundStyle(GlassInk.tertiary)
                        }
                        .coreFont(size: MacTextSize.body, weight: .medium)
                        .padding(.horizontal, Space.s3)
                        .frame(height: MacSize.controlMd)
                        .background(GlassInk.well, in: coreShape(Radius.control))
                    }
                    .help("What runs in it now: Stop, Pause, Resume or Force Quit")
                    CoreIconButton(
                        symbol: "arrow.up.left.and.arrow.down.right", label: "Focus: only the terminal (⇧⌘F)",
                        selected: model.focus
                    ) { model.toggleFocus() }
                    if width != .narrow {
                        CoreIconButton(
                            symbol: "rectangle.split.2x1",
                            label: model.splitID == nil ? "Split in two (⌘D)" : "Close the split (⌘D)",
                            selected: model.splitID != nil
                        ) { model.toggleSplit() }
                    }
                    if width == .wide {
                        Button("Detach") { model.detach(item.id) }
                            .buttonStyle(CoreButtonStyle(.plain))
                            .help("Close it here, keep it running on the machine")
                    }
                    Button("End…") { model.askEnd(item.id) }
                        .buttonStyle(CoreButtonStyle(.quietDanger))
                        .help("End the shell and everything running in it (⌘⌫)")
                }
                CoreDropdown(items: TerminalMenus.more(item, model: model)) {
                    Image(systemName: "ellipsis").frame(width: MacSize.controlMd, height: MacSize.controlMd)
                }
                .help("More")
            }
            .fixedSize()
        }
        .padding(.leading, width == .narrow ? 0 : Space.s2)
        .padding(.vertical, Space.s1)
        .padding(.bottom, Space.s2)
    }

    @ViewBuilder private var name: some View {
        if model.renaming == item.id {
            TextField("Terminal name", text: $newName)
                .textFieldStyle(.plain)
                .coreFont(size: MacTextSize.title, weight: .semibold)
                .padding(.horizontal, Space.s2)
                .frame(width: Space.s8 * 9 - Space.s2, height: MacSize.controlMd)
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
            Text(item.title).coreFont(size: MacTextSize.title, weight: .semibold).lineLimit(1)
                .help("Double-click to rename")
                .onTapGesture(count: 2) { model.renaming = item.id }
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var facts: some View {
        let machine = model.machine(item.machineID)
        return HStack(spacing: Space.s3) {
            Label(machine?.name ?? "Machine", systemImage: machine?.symbol ?? "server.rack")
            Label(item.folder.label, systemImage: item.folder.symbol)
            if let branch = item.branch, width == .wide {
                Label(branch, systemImage: "arrow.triangle.branch")
            }
        }
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.secondary)
    }
}

/// One pane of a split: a thin head (click to focus it, × closes the pane), then the well. The other pane's text dims.
private struct TerminalPane: View {
    let item: TerminalItem
    @Environment(TerminalsModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let on = model.paneID == item.id
        VStack(alignment: .leading, spacing: model.focus ? 0 : Space.s1h) {
            if !model.focus { head(on: on) }
            TerminalWell(item: item, dimmed: !on)
                .overlay(alignment: .topTrailing) {
                    // In Focus the head is a small label that shows on hover.
                    if model.focus {
                        head(on: on).padding(.trailing, Space.half)
                            .coreGlass(radius: Radius.control)
                            .padding(Space.s1h)
                            .opacity(hovering ? 1 : 0)
                    }
                }
        }
        .onHover { hovering = $0 }
        .animation(Motion.out(Motion.hover), value: hovering)
        .simultaneousGesture(TapGesture().onEnded { model.paneID = item.id })
    }

    private func head(on: Bool) -> some View {
        let machine = model.machine(item.machineID)?.name ?? ""
        return HStack(spacing: Space.s2) {
            TerminalSquare(look: model.look(item))
            Text(item.title).fontWeight(.semibold).foregroundStyle(on ? GlassInk.primary : GlassInk.secondary)
            Text("\(machine) · \(item.folder.label)").foregroundStyle(GlassInk.tertiary).lineLimit(1)
            Spacer(minLength: 0)
            Button {
                model.closePane(item.id)
            } label: {
                Image(systemName: "xmark").coreFont(size: MacTextSize.meta, weight: .medium)
                    .frame(width: MacSize.controlSm, height: MacSize.controlSm)
            }
            .buttonStyle(CoreQuietPressStyle(hoverFill: true))
            .help("Close this pane (the terminal keeps running)")
        }
        .coreFont(size: MacTextSize.detail)
        .padding(.leading, Space.s2)
        .frame(height: MacSize.controlMd)
        .contentShape(Rectangle())
        .onTapGesture { model.paneID = item.id }
    }
}
