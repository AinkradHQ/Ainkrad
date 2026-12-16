import AinkradUI
import SwiftUI

/// The list: every terminal under its machine, each with the dark strip of its last line.
struct TerminalListView: View {
    let width: TerminalWidth
    var findFocused: FocusState<Bool>.Binding
    @Environment(TerminalsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @State private var shown = false
    @Namespace private var glide

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Space.s4) {
            header
            if !model.loaded {
                // Before the first load nobody knows yet: no rows, no key bar, no empty state.
                Text("Loading terminals…").coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .coreIsland()
            } else if model.listed.isEmpty {
                empty.frame(maxWidth: .infinity, maxHeight: .infinity).coreIsland()
            } else if model.groups.isEmpty && !model.query.isEmpty {
                CoreStateCard(
                    symbol: "magnifyingglass", title: "No terminal matches",
                    line: "Nothing named, running or printing “\(model.query)”.",
                    primary: CoreAction("Clear Find") { model.query = "" }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .coreIsland()
            } else {
                // The card fits its rows, and scrolls once they're taller than the window.
                list.frame(maxWidth: .infinity).coreIsland().frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(Space.s4)
        .onAppear { shown = true }
        .onChange(of: model.query) {
            // The highlight stays on a row that still shows.
            let all = TerminalList.order(model.groups)
            if !all.contains(where: { $0.id == model.selection }) { model.selection = all.first?.id }
        }
    }

    // MARK: Header

    /// The app header every app uses: the title and its counts at the left; Find and New Terminal at the right, under
    /// it when the window is narrow.
    private var header: some View {
        @Bindable var model = model
        return AppHeader {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Terminals").coreFont(size: MacTextSize.greeting, weight: .bold).accessibilityAddTraits(.isHeader)
                Text(TerminalList.summary(model.listed, machines: model.machines))
                    .coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary).lineLimit(1)
            }
        } actions: {
            CoreSearchField(
                "Find a terminal", text: $model.query, keys: "⌥⌘F", focus: findFocused, height: MacSize.controlLg
            )
            .frame(width: TerminalMetrics.find)
            .help("Find a terminal by name, folder, machine or output (⌥⌘F)")
            NewTerminalButton()
        }
    }

    // MARK: List

    private var list: some View {
        let groups = model.groups
        let index = Dictionary(
            TerminalList.order(groups).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = VStack(alignment: .leading, spacing: Space.s3) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 0) {
                    GroupHead(group: group)
                    ForEach(group.terminals) { t in
                        TerminalRow(item: t, width: width, offline: !group.machine.online, glide: glide)
                            .id(t.id)
                            // One that ends leaves: it fades, and the rows close the gap.
                            .transition(.opacity)
                            .coreRise(shown, min(index[t.id] ?? 0, TerminalMetrics.riseCap))
                    }
                }
            }
        }
        .padding(Space.s2)
        .coreAnimation(Motion.out(Motion.ui), value: TerminalList.order(groups).map(\.id))
        // The rows scroll once they're taller than the window; the key hints stay pinned under them, as the
        // launcher's footer does.
        return VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ViewThatFits(in: .vertical) {
                    rows
                    ScrollView { rows }.scrollIndicators(.never)
                }
                // ↑ ↓ keep the highlighted row in view.
                .onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
            }
            if width != .narrow { keyHints }
        }
    }

    private var keyHints: some View {
        HStack(spacing: Space.s5) {
            hint(["↑", "↓"], "Move")
            hint(["↩"], "Open")
            hint([ShellShortcut.newTerminal.keys], "New Terminal")
            hint([ShellShortcut.newTerminalAdvanced.keys], "New Terminal…")
            hint(["⌘⌫"], "End…")
        }
        .coreFont(size: MacTextSize.detail)
        .foregroundStyle(GlassInk.tertiary)
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Space.s3)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func hint(_ keys: [String], _ words: String) -> some View {
        HStack(spacing: Space.s1) {
            ForEach(keys.filter { !$0.isEmpty }, id: \.self) { CoreKeycap($0) }
            Text(words)
        }
    }

    // MARK: Empty

    private var empty: some View {
        let style = Prefs.terminalStyle(.standard, reduceMotion: true)
        let names = model.machines.map(\.name)
        let machines = names.isEmpty ? "any of your machines" : TerminalList.either(names)
        return VStack(spacing: Space.s3) {
            Text("~ ❯ █")
                .font(style.font.swiftUI(MacTextSize.body))
                .foregroundStyle(TerminalColors.color(style.colors.text))
                .padding(Space.s4)
                .frame(width: TerminalMetrics.emptyTerm, alignment: .leading)
                .background(TerminalColors.color(style.colors.background), in: coreShape(Radius.cardMac))
                .accessibilityHidden(true)
            CoreStateCard(
                symbol: Route.terminals.symbol, title: "No terminals yet",
                line:
                    "Open a shell on \(machines). It keeps running when you close Ainkrad, until the machine restarts.")
            HStack(spacing: Space.s2) {
                Button("Choose Machine and Folder…") { model.showSheet() }
                    .buttonStyle(CoreButtonStyle(.secondary))
                    .environment(\.coreKeycap, ShellShortcut.newTerminalAdvanced.keys)
                Button {
                    model.quickOpen()
                } label: {
                    Label("New Terminal", systemImage: "plus")
                }
                .buttonStyle(CoreButtonStyle(.prominent, busy: model.creating))
                .environment(\.coreKeycap, ShellShortcut.newTerminal.keys)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "New Terminal" (⌘T) and its menu: the header's action tile, and the ways to open one.
struct NewTerminalButton: View {
    @Environment(TerminalsModel.self) private var model
    @Environment(ShellModel.self) private var shell

    var body: some View {
        HStack(spacing: Space.s1) {
            // The same button as Machines' "Add Machine…": prominent, large, its key in a keycap.
            Button {
                model.quickOpen()
            } label: {
                Label("New Terminal", systemImage: "plus")
            }
            .buttonStyle(CoreButtonStyle(.prominent, size: .large, busy: model.creating))
            .environment(\.coreKeycap, ShellShortcut.newTerminal.keys)
            .help(
                "Open a terminal on \(model.quickMachine?.name ?? "a machine") in its home folder"
                    + Keys.of(.newTerminal))
            CoreDropdown(items: menu) { CoreIconLabel("chevron.down") }
                .help("More ways to open a terminal")
                .accessibilityLabel("More ways to open a terminal")
        }
        .fixedSize()
    }

    private var menu: [CoreDropdownItem] {
        [
            CoreDropdownItem(
                "New Terminal on \(model.quickMachine?.name ?? "a machine")", symbol: "plus",
                enabled: model.quickMachine != nil, note: ShellShortcut.newTerminal.keys
            ) { model.quickOpen() },
            CoreDropdownItem(
                "New Terminal…", symbol: Route.terminals.symbol, note: ShellShortcut.newTerminalAdvanced.keys
            ) { model.showSheet() },
            CoreDropdownItem("Terminals Settings…", symbol: "gearshape", note: ShellShortcut.settings.keys) {
                shell.settings.open(.terminals)
                shell.go(.settings)
            },
        ]
    }
}

/// A machine's heading, as AI Sessions heads its groups: the name, offline and when it was last seen, the count, and
/// + for one more.
struct GroupHead: View {
    let group: TerminalList.Group
    /// The list's heading offers + for one more; the rail's doesn't (it has its own +).
    var adds = true
    @Environment(TerminalsModel.self) private var model

    var body: some View {
        let m = group.machine
        HStack(spacing: Space.s2) {
            Text(m.name).coreFont(size: MacTextSize.detail, weight: .semibold).foregroundStyle(GlassInk.secondary)
            if !m.online {
                Text("Offline · last seen \(m.lastSeen.map { RelativeAge.ago($0, now: .now) } ?? "a while ago")")
                    .coreFont(size: MacTextSize.meta, weight: .medium).foregroundStyle(GlassInk.tertiary)
            }
            Spacer(minLength: 0)
            CountBadge(group.terminals.count, tone: .neutral, label: "terminals")
            if m.online, adds {
                CoreIconButton(symbol: "plus", label: "Open a terminal on \(m.name) (home folder)") {
                    model.quickOpen(on: m.id)
                }
            }
        }
        .padding(.horizontal, Space.s3)
        .frame(height: MacSize.controlMd)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One terminal: its state, name, folder, the strip of its last line, its state in words and its age.
private struct TerminalRow: View {
    let item: TerminalItem
    let width: TerminalWidth
    let offline: Bool
    let glide: Namespace.ID
    @Environment(TerminalsModel.self) private var model
    @State private var hover = false
    @AppStorage(Prefs.terminalTheme) private var theme: TerminalTheme
    @AppStorage(Prefs.terminalFont) private var font: TerminalFont

    var body: some View {
        let look = model.look(item)
        let style = TerminalStyle(theme: theme, font: font)
        Button {
            model.open(item.id)
        } label: {
            Group {
                switch width {
                case .wide: wide(look, style)
                case .medium: medium(look, style)
                case .narrow: narrow(look, style)
                }
            }
            .padding(.horizontal, Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Every list selects alike: the selection glides between rows, the hover is the quiet well.
            .background {
                CoreSelectionFill(
                    selected: model.selection == item.id, hover: hover, id: "terminals.selection", glide: glide)
            }
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .coreFlash(model.flashes[item.id])
        .coreContextMenu { TerminalMenus.row(item, model: model) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.folder.label), \(look.word)")
        .accessibilityHint("Opens the terminal")
    }

    private func wide(_ look: TerminalLook, _ style: TerminalStyle) -> some View {
        HStack(spacing: Space.s3) {
            StatusDot(color: look.color).opacity(fade)
            name.frame(minWidth: TerminalMetrics.nameMin, maxWidth: TerminalMetrics.name, alignment: .leading)
            CoreChip(item.folder.label, symbol: item.folder.symbol, compact: true)
                .frame(minWidth: TerminalMetrics.folderMin, maxWidth: TerminalMetrics.folder, alignment: .leading)
                .help(item.folder.label).opacity(fade)
            strip(look, style)
            stateWords(look).frame(width: TerminalMetrics.state, alignment: .leading)
            age.frame(width: TerminalMetrics.age, alignment: .trailing)
        }
        .frame(height: TerminalMetrics.row)
    }

    private func medium(_ look: TerminalLook, _ style: TerminalStyle) -> some View {
        HStack(spacing: Space.s3) {
            StatusDot(color: look.color).opacity(fade)
            VStack(alignment: .leading, spacing: Space.half) {
                name
                Label(item.folder.label, systemImage: item.folder.symbol).labelStyle(.titleAndIcon).opacity(fade)
                    .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary).lineLimit(1)
            }
            .frame(width: TerminalMetrics.name, alignment: .leading)
            strip(look, style)
            stateWords(look).frame(width: TerminalMetrics.stateMedium, alignment: .leading)
            age.frame(width: TerminalMetrics.ageMedium, alignment: .trailing)
        }
        .frame(height: TerminalMetrics.rowMedium)
    }

    private func narrow(_ look: TerminalLook, _ style: TerminalStyle) -> some View {
        VStack(alignment: .leading, spacing: Space.s1h) {
            HStack(spacing: Space.s3) {
                StatusDot(color: look.color).opacity(fade)
                name
                Spacer(minLength: Space.s2)
                stateWords(look)
                age
            }
            strip(look, style).padding(.leading, Space.s4 + Space.s3)
        }
        .padding(.vertical, Space.s2h)
    }

    /// An offline machine's row: its words fade; its last line keeps its colours, a little dimmed, so it still reads
    /// in Day as in Night.
    private var fade: Double { offline ? TerminalMetrics.offlineRow : 1 }

    private func strip(_ look: TerminalLook, _ style: TerminalStyle) -> some View {
        LastLineStrip(text: item.lastLine, look: look, style: style).opacity(offline ? TerminalMetrics.offlineStrip : 1)
    }

    private var name: some View {
        Text(item.title).coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
            .lineLimit(1).help(item.title).opacity(fade)
    }

    /// The state in words; an idle terminal Core will close says when instead (Keep Open is in its menu).
    private func stateWords(_ look: TerminalLook) -> some View {
        Group {
            if let closes = item.closesAt, item.state.isRunning {
                TimelineView(.everyMinute) { context in
                    Label(TerminalIdle.words(closes, now: context.date), systemImage: "clock")
                }
                .foregroundStyle(GlassInk.amberInk)
            } else {
                Text(look.word).fontWeight(look.tone == .bell ? .semibold : .regular).foregroundStyle(look.ink)
            }
        }
        .coreFont(size: MacTextSize.detail)
        .lineLimit(1)
        .opacity(fade)
    }

    /// Its age, kept current while it shows.
    private var age: some View {
        TimelineView(.everyMinute) { context in
            Text(RelativeAge.short(item.startedAt, now: context.date)).coreFont(size: MacTextSize.meta)
                .monospacedDigit().foregroundStyle(GlassInk.tertiary).lineLimit(1)
        }
        .opacity(fade)
    }
}
