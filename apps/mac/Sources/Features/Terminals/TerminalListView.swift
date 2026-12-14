import AinkradUI
import SwiftUI

/// The mockup's column widths and heights, from the spacing scale.
enum TerminalMetrics {
    static let name: CGFloat = Space.s8 * 5 + Space.s5
    static let folder: CGFloat = Space.s8 * 6 + Space.s2
    static let state: CGFloat = Space.s8 * 6 + Space.s2
    static let stateMedium: CGFloat = Space.s8 * 5 + Space.s5
    static let age: CGFloat = Space.s8 + Space.s4
    static let row: CGFloat = Space.s8 + Space.s3
    static let rowMedium: CGFloat = Space.s8 + Space.s5
    static let find: CGFloat = Space.s8 * 8 + Space.s1
    static let rail: CGFloat = Space.s8 * 9
    static let railMedium: CGFloat = Space.s8 * 7 + Space.s4
    /// The empty state's little terminal.
    static let emptyTerm: CGFloat = Space.s8 * 10
}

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
            Group {
                if !model.loaded {
                    // Before the first load nobody knows yet: no rows, no key bar, no empty state.
                    Text("Loading terminals…").coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.items.isEmpty {
                    empty
                } else if model.groups.isEmpty && !model.query.isEmpty {
                    CoreStateCard(
                        symbol: "magnifyingglass", title: "No terminal matches",
                        line: "Nothing named, running or printing “\(model.query)”.",
                        primary: CoreAction("Clear Find") { model.query = "" }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    list
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coreIsland()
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
        return HStack(alignment: width == .narrow ? .top : .center, spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Terminals").coreFont(size: MacTextSize.greeting, weight: .bold).accessibilityAddTraits(.isHeader)
                Text(TerminalList.summary(model.items, machines: model.machines))
                    .coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary).lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: Space.s3)
            CoreSearchField("Find a terminal", text: $model.query, keys: "⌥⌘F", focus: findFocused)
                .frame(maxWidth: width == .narrow ? .infinity : TerminalMetrics.find)
                .help("Find a terminal by name, folder, machine or output (⌥⌘F)")
            NewTerminalButton()
        }
        .padding(.horizontal, Space.s2)
        .padding(.top, Space.s3)
    }

    // MARK: List

    private var list: some View {
        let groups = model.groups
        let index = Dictionary(
            TerminalList.order(groups).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 0) {
                        GroupHead(group: group)
                        ForEach(group.terminals) { t in
                            TerminalRow(item: t, width: width, offline: !group.machine.online)
                                .coreRise(shown, min(index[t.id] ?? 0, 8))
                        }
                    }
                }
                if width != .narrow { keyHints }
            }
            .padding(Space.s2)
        }
        .scrollIndicators(.never)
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
        let machines = names.isEmpty ? "any of your machines" : ListFormatter.localizedString(byJoining: names)
        return VStack(spacing: Space.s1) {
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
                    "Open a shell on \(machines). It keeps running when you close Ainkrad, until the machine restarts.",
                secondary: CoreAction("Choose Machine and Folder…") { model.showSheet() },
                primary: CoreAction("New Terminal") { model.quickOpen() })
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
            .buttonStyle(CoreButtonStyle(.prominent, busy: model.creating))
            .environment(\.coreKeycap, ShellShortcut.newTerminal.keys)
            .help("Open a terminal on \(model.quickMachine?.name ?? "a machine") in its home folder (⌘T)")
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
    @Environment(\.accessibilityReduceMotion) private var reduce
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
        .opacity(offline ? 0.5 : 1)
        .bellFlash(model.bells[item.id])
        .coreContextMenu { TerminalMenus.row(item, model: model) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title), \(item.folder.label), \(look.word)")
        .accessibilityHint("Opens the terminal")
    }

    private func wide(_ look: TerminalLook, _ style: TerminalStyle) -> some View {
        HStack(spacing: Space.s3) {
            TerminalSquare(look: look)
            name.frame(width: TerminalMetrics.name, alignment: .leading)
            CoreChip(item.folder.label, symbol: item.folder.symbol, compact: true)
                .frame(width: TerminalMetrics.folder, alignment: .leading)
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
            age.frame(width: Space.s8 + Space.s2, alignment: .trailing)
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

    private func stateWords(_ look: TerminalLook) -> some View {
        Text(look.word).coreFont(size: MacTextSize.detail, weight: look.tone == .bell ? .semibold : .regular)
            .foregroundStyle(look.ink).lineLimit(1)
    }

    private var age: some View {
        Text(RelativeAge.short(item.startedAt, now: .now)).coreFont(size: MacTextSize.meta).monospacedDigit()
            .foregroundStyle(GlassInk.tertiary).lineLimit(1)
    }
}

extension View {
    /// The bell: one soft wash over the row when it rings, fading out; never a loop.
    func bellFlash(_ rang: Date?) -> some View { modifier(BellFlash(rang: rang)) }
}

private struct BellFlash: ViewModifier {
    let rang: Date?
    @State private var lit = false

    func body(content: Content) -> some View {
        content
            .background(GlassInk.live.opacity(lit ? 0.22 : 0), in: coreShape(Radius.control))
            .onChange(of: rang) { _, new in
                guard new != nil else { return }
                lit = true
                withAnimation(.easeOut(duration: Motion.flash)) { lit = false }
            }
    }
}
