import AinkradUI
import SwiftUI

/// The list: every terminal under its machine, each with the dark strip of its last line.
struct TerminalListView: View {
    let width: TerminalWidth
    var findFocused: FocusState<Bool>.Binding
    @Environment(TerminalsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @State private var shown = false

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

    private var header: some View {
        @Bindable var model = model
        let title = VStack(alignment: .leading, spacing: Space.s1) {
            Text("Terminals").coreFont(size: MacTextSize.greeting, weight: .bold).accessibilityAddTraits(.isHeader)
            Text(TerminalList.summary(model.listed, machines: model.machines))
                .coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary).lineLimit(1)
        }
        let find = CoreSearchField("Find a terminal", text: $model.query, keys: "⌥⌘F", focus: findFocused)
            .help("Find a terminal by name, folder, machine or output (⌥⌘F)")
        return Group {
            if width == .narrow {
                // At 640 Find takes its own row, beside New Terminal.
                VStack(alignment: .leading, spacing: Space.s3) {
                    title
                    HStack(spacing: Space.s3) {
                        find.frame(maxWidth: .infinity)
                        NewTerminalButton()
                    }
                }
            } else {
                HStack(spacing: Space.s3) {
                    title.layoutPriority(1)
                    Spacer(minLength: Space.s3)
                    find.frame(maxWidth: TerminalMetrics.find)
                    NewTerminalButton()
                }
            }
        }
        .padding(.horizontal, Space.s2)
        .padding(.top, Space.s3)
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
                        TerminalRow(item: t, width: width, offline: !group.machine.online)
                            .id(t.id)
                            // One that ends leaves: it fades, and the rows close the gap.
                            .transition(.opacity)
                            .coreRise(shown, min(index[t.id] ?? 0, TerminalMetrics.riseCap))
                    }
                }
            }
            if width != .narrow { keyHints }
        }
        .padding(Space.s2)
        .coreAnimation(Motion.out(Motion.ui), value: TerminalList.order(groups).map(\.id))
        return ScrollViewReader { proxy in
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }.scrollIndicators(.never)
            }
            // ↑ ↓ keep the highlighted row in view.
            .onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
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
        .padding(.horizontal, Space.s2)
        .padding(.top, Space.s3)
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

/// "New Terminal ⌘T" and its menu: at once on the last machine, the sheet, or Terminals settings.
struct NewTerminalButton: View {
    @Environment(TerminalsModel.self) private var model
    @Environment(ShellModel.self) private var shell

    var body: some View {
        HStack(spacing: Space.half) {
            Button {
                model.quickOpen()
            } label: {
                Label("New Terminal", systemImage: "plus")
            }
            // A quiet well, as the mockup's header button; the one accent action is the sheet's Open Terminal.
            .buttonStyle(CoreButtonStyle(.secondary, busy: model.creating))
            .environment(\.coreKeycap, ShellShortcut.newTerminal.keys)
            .help(
                "Open a terminal on \(model.quickMachine?.name ?? "a machine") in its home folder\(Keys.of(.newTerminal))"
            )
            CoreDropdown(items: menu) {
                Image(systemName: "chevron.down").coreFont(size: MacTextSize.meta, weight: .semibold)
                    .frame(width: MacSize.controlMd, height: MacSize.controlMd)
                    .background(GlassInk.well, in: coreShape(Radius.control))
            }
            .help("More ways to open a terminal")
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

/// A machine's heading: its name, online or when it was last seen, how many terminals, and + for one more.
private struct GroupHead: View {
    let group: TerminalList.Group
    @Environment(TerminalsModel.self) private var model

    var body: some View {
        let m = group.machine
        HStack(spacing: Space.s2) {
            IconTile(m.symbol, hue: .accent, size: Space.s6)
            Text(m.name).coreFont(size: MacTextSize.title, weight: .semibold)
            HStack(spacing: Space.s1h) {
                StatusDot(color: m.online ? GlassInk.secondary : GlassInk.tertiary)
                Text(
                    m.online
                        ? "Online"
                        : "Offline · last seen \(m.lastSeen.map { RelativeAge.ago($0, now: .now) } ?? "a while ago")")
            }
            .coreFont(size: MacTextSize.detail)
            .foregroundStyle(GlassInk.secondary)
            Text("\(group.terminals.count) \(group.terminals.count == 1 ? "terminal" : "terminals")")
                .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
            Spacer(minLength: 0)
            if m.online {
                CoreIconButton(symbol: "plus", label: "Open a terminal on \(m.name) (home folder)") {
                    model.quickOpen(on: m.id)
                }
            }
        }
        .frame(height: TerminalMetrics.row)
        .padding(.horizontal, Space.s2)
    }
}

/// One terminal: its state, name, folder, the strip of its last line, its state in words and its age.
private struct TerminalRow: View {
    let item: TerminalItem
    let width: TerminalWidth
    let offline: Bool
    @Environment(TerminalsModel.self) private var model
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
            .padding(.horizontal, Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                model.selection == item.id ? GlassInk.selection : .clear, in: coreShape(Radius.control)
            )
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(CoreQuietPressStyle(hoverFill: model.selection != item.id))
        .opacity(offline ? TerminalMetrics.offlineRow : 1)
        .bellFlash(model.flashes[item.id])
        .coreContextMenu { TerminalMenus.row(item, model: model) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.folder.label), \(look.word)")
        .accessibilityHint("Opens the terminal")
    }

    private func wide(_ look: TerminalLook, _ style: TerminalStyle) -> some View {
        HStack(spacing: Space.s3) {
            TerminalSquare(look: look)
            name.frame(minWidth: TerminalMetrics.nameMin, maxWidth: TerminalMetrics.name, alignment: .leading)
            CoreChip(item.folder.label, symbol: item.folder.symbol, compact: true)
                .frame(minWidth: TerminalMetrics.folderMin, maxWidth: TerminalMetrics.folder, alignment: .leading)
                .help(item.folder.label)
            LastLineStrip(text: item.lastLine, look: look, style: style)
            stateWords(look).frame(width: TerminalMetrics.state, alignment: .leading)
            age.frame(width: TerminalMetrics.age, alignment: .trailing)
        }
        .frame(height: TerminalMetrics.row)
    }

    private func medium(_ look: TerminalLook, _ style: TerminalStyle) -> some View {
        HStack(spacing: Space.s3) {
            TerminalSquare(look: look)
            VStack(alignment: .leading, spacing: Space.half) {
                name
                Label(item.folder.label, systemImage: item.folder.symbol).labelStyle(.titleAndIcon)
                    .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary).lineLimit(1)
            }
            .frame(width: TerminalMetrics.name, alignment: .leading)
            LastLineStrip(text: item.lastLine, look: look, style: style)
            stateWords(look).frame(width: TerminalMetrics.stateMedium, alignment: .leading)
            age.frame(width: TerminalMetrics.ageMedium, alignment: .trailing)
        }
        .frame(height: TerminalMetrics.rowMedium)
    }

    private func narrow(_ look: TerminalLook, _ style: TerminalStyle) -> some View {
        VStack(alignment: .leading, spacing: Space.s1h) {
            HStack(spacing: Space.s3) {
                TerminalSquare(look: look)
                name
                Spacer(minLength: Space.s2)
                stateWords(look)
                age
            }
            LastLineStrip(text: item.lastLine, look: look, style: style).padding(.leading, Space.s4 + Space.s3)
        }
        .padding(.vertical, Space.s2h)
    }

    private var name: some View {
        Text(item.title).coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
            .lineLimit(1).help(item.title)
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
    }

    /// Its age, kept current while it shows.
    private var age: some View {
        TimelineView(.everyMinute) { context in
            Text(RelativeAge.short(item.startedAt, now: context.date)).coreFont(size: MacTextSize.meta)
                .monospacedDigit().foregroundStyle(GlassInk.tertiary).lineLimit(1)
        }
    }
}

extension View {
    /// The bell: one soft wash over the row when it rings, fading out; never a loop.
    func bellFlash(_ rang: Date?, radius: CGFloat = Radius.control) -> some View {
        modifier(BellFlash(rang: rang, radius: radius))
    }
}

private struct BellFlash: ViewModifier {
    let rang: Date?
    let radius: CGFloat
    @State private var lit = false

    func body(content: Content) -> some View {
        content
            .overlay {
                coreShape(radius).fill(GlassInk.live.opacity(lit ? TerminalMetrics.bellWash : 0)).allowsHitTesting(
                    false)
            }
            .onChange(of: rang) { _, new in
                guard new != nil else { return }
                lit = true
                withAnimation(.easeOut(duration: Motion.flash)) { lit = false }
            }
    }
}
