import AinkradUI
import AppKit
import SwiftUI

/// ⌘K: a dimmed window with the launcher near the top. Type to filter; ↑ ↓ move, Return runs, Esc or a click outside
/// closes.
struct LauncherOverlay: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        GeometryReader { g in
            let top = g.size.height * Launcher.topInset
            ZStack(alignment: .top) {
                Scrim(opacity: Scrim.popup) { shell.launcherOpen = false }
                LauncherPanel(room: g.size.height - top)
                    .padding(.top, top)
                    .coreModalEntrance()
            }
        }
        .ignoresSafeArea()
    }
}

/// The launcher, as the old Core app drew it: the A mark and a large field, then the rows, each an icon tile, its title
/// (the matched letters in the accent) and its keys, with one highlight that glides between rows; hints at the foot.
private struct LauncherPanel: View {
    /// The window's height under the panel's top: the list and the command box have to fit in it.
    let room: CGFloat
    @Environment(ShellModel.self) private var shell
    @Environment(SessionsModel.self) private var sessions
    @Environment(ProjectsModel.self) private var projects
    @Environment(BrainModel.self) private var brain
    @Environment(AppWindows.self) private var windows
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var query = ""
    /// The selected row's entry, so a row that sorts ahead never puts another command under Return.
    @State private var picked: String?
    /// When `picked` last changed: a click right after can't answer.
    @State private var pickedAt = Date.distantPast
    /// The height of the whole command in the box, and the row it was measured for.
    @State private var measured: (row: String, height: CGFloat)?
    /// Where the command box ends, from the panel's top: past `room` it is cut off by the window.
    @State private var boxBottom = CGFloat.infinity
    /// The rows for the query, kept until the query or something they were read from changes: ranking everything on
    /// each arrow key and hover was too much.
    @State private var found: [LauncherRow]?
    /// Bumped when something the rows were read from changes.
    @State private var changes = 0
    /// When the keyboard last moved the selection: rows scrolling under a still pointer must not take it back.
    @State private var keyAt = Date.distantPast
    @Namespace private var glide
    @FocusState private var typing: Bool

    private var ranked: [LauncherRow] {
        Launcher.rank(Launcher.entries(shell, stores: sessions.stores, query: query), query: query)
    }

    var body: some View {
        let rows = found ?? ranked
        let at = Launcher.selection(rows, picked: picked)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s3) {
                AinkradMark().frame(width: 22, height: 22)
                // ponytail: a bare field; AinkradUI's CoreTextField carries a label and a field surface the launcher
                // does not want. Proposed for AinkradUI as a search-field style.
                TextField(
                    "Launcher", text: $query,
                    prompt: Text("Go to or do anything…").foregroundStyle(GlassInk.secondary)
                )
                .textFieldStyle(.plain)
                .coreFont(size: MacTextSize.large)
                .foregroundStyle(GlassInk.primary)
                .focused($typing)
                .onSubmit { if let at { press(rows[at], selected: true) } }
                .onKeyPress(.downArrow) { move(1, rows) }
                .onKeyPress(.upArrow) { move(-1, rows) }
                .accessibilityLabel("Go to or do anything")
            }
            .padding(.horizontal, Space.s4)
            .frame(height: Self.fieldHeight)
            ScrollViewReader { proxy in
                ScrollView {
                    list(rows, on: at).padding(.horizontal, Space.s2)
                }
                .scrollIndicators(.never)
                .frame(height: Self.listHeight(rows, max: listRoom(rows)))
                .onChange(of: picked) {
                    guard let picked, Date().timeIntervalSince(keyAt) < 0.3 else { return }
                    withAnimation(reduce ? nil : Motion.out(Motion.ui)) { proxy.scrollTo(picked) }
                }
            }
            // Under the list, so the rows never move when the box appears or grows.
            if let at, let ask = rows[at].entry.ask { command(ask, row: rows[at].id) }
            footer
        }
        .frame(width: 640)
        .coordinateSpace(.named(Self.space))
        .coreFrame(radius: Radius.pane + Space.s1)
        .onAppear { pickFirst(refresh()) }
        .coreTypesOnAppear($typing)
        .onChange(of: query) { pickFirst(refresh()) }
        .onChange(of: changes) { _ = refresh() }
        .coreEscape {
            shell.launcherOpen = false
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Launcher")
    }

    static let fieldHeight: CGFloat = 60
    private nonisolated static let space = "launcher"

    /// Ranks again, and watches what that read so the next change ranks once more.
    private func refresh() -> [LauncherRow] {
        let rows = withObservationTracking {
            ranked
        } onChange: {
            Task { @MainActor in changes += 1 }
        }
        found = rows
        return rows
    }

    /// The list's most: what the window leaves after the field and the footer, and after the command box while any
    /// row has one, so the rows never move when it appears.
    private func listRoom(_ rows: [LauncherRow]) -> CGFloat {
        let box = rows.contains { $0.entry.ask != nil } ? Self.commandHeight + Space.s2 + Space.s3 * 2 + Space.s8 : 0
        return max(0, min(440, room - Self.fieldHeight - Self.footerHeight - box))
    }

    /// All of the command the selected Allow or Deny row answers: the row itself has room for one line.
    private func command(_ text: String, row: String) -> some View {
        let height = measured?.row == row ? measured?.height : nil
        return VStack(alignment: .leading, spacing: Space.s1) {
            ScrollView {
                Text(text).coreFont(size: MacTextSize.detail, design: .monospaced)
                    .foregroundStyle(GlassInk.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        measured = (row, $0)
                    }
            }
            .frame(height: min(height ?? Self.commandHeight, Self.commandHeight))
            .id(row)
            if let height, height > Self.commandHeight {
                Text("This command is longer than the box. Return opens its AI Session.")
                    .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.secondary)
            }
        }
        .padding(Space.s3)
        .coreWell(radius: Radius.control)
        .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named(Self.space)).maxY
        } action: {
            boxBottom = $0
        }
        .padding(.horizontal, Space.s2)
        .padding(.top, Space.s2)
    }

    private static let commandHeight: CGFloat = 160

    @ViewBuilder private func list(_ rows: [LauncherRow], on at: Int?) -> some View {
        if rows.isEmpty {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Nothing matches “\(query)”").coreFont(size: MacTextSize.headline, weight: .semibold)
                Text("Try fewer letters, or the first letters of each word.").coreFont(size: MacTextSize.body)
                    .foregroundStyle(GlassInk.secondary)
            }
            .foregroundStyle(GlassInk.primary)
            .padding(Space.s3)
            .frame(maxWidth: .infinity, minHeight: Self.emptyHeight, alignment: .topLeading)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { n, row in
                    VStack(alignment: .leading, spacing: 0) {
                        if n == 0 || rows[n - 1].entry.group != row.entry.group {
                            GroupTitle(text: row.entry.group.title)
                        }
                        Item(row: row, on: n == at, glide: glide) {
                            if Date().timeIntervalSince(keyAt) > 0.3 { pick(Launcher.hover(row.entry, picked: picked)) }
                        } action: {
                            press(row, selected: n == at)
                        }
                    }
                    .id(row.id)
                }
            }
            .coreAnimation(Motion.out(Motion.hover), value: at)
        }
    }

    private var footer: some View {
        HStack(spacing: Space.s4) {
            hint("↑↓", "move")
            hint("↩", "open")
            hint("esc", "close")
        }
        .coreFont(size: MacTextSize.meta)
        .foregroundStyle(GlassInk.secondary)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, Space.s4)
        .frame(height: Self.footerHeight)
    }

    private func hint(_ keys: String, _ label: String) -> some View {
        HStack(spacing: Space.s1) {
            CoreKeycap(keys)
            Text(label)
        }
    }

    static let footerHeight: CGFloat = 44
    static let emptyHeight: CGFloat = 64

    /// The list's height: whole headers and rows from the top, up to 440 pt, so the resting list never cuts a row.
    static func listHeight(_ rows: [LauncherRow], max: CGFloat = 440) -> CGFloat {
        guard !rows.isEmpty else { return emptyHeight }
        var height: CGFloat = 0
        for (n, row) in rows.enumerated() {
            let header = n == 0 || rows[n - 1].entry.group != row.entry.group
            let next = (header ? GroupTitle.height : 0) + Item.height
            if height + next > max { break }
            height += next
        }
        return height
    }

    private func move(_ step: Int, _ rows: [LauncherRow]) -> KeyPress.Result {
        guard !rows.isEmpty else { return .handled }
        keyAt = Date()
        let next = Launcher.selection(rows, picked: picked).map { ($0 + step + rows.count) % rows.count }
        pick(rows[next ?? (step > 0 ? 0 : rows.count - 1)].id)
        return .handled
    }

    private func pick(_ id: String?) {
        guard id != picked else { return }
        picked = id
        pickedAt = Date()
    }

    private func pickFirst(_ rows: [LauncherRow]) {
        pick(Launcher.selection(rows, picked: nil).map { rows[$0].id })
    }

    /// Return or a click.
    private func press(_ row: LauncherRow, selected: Bool) {
        let whole =
            measured.map {
                $0.row == row.id
                    && Launcher.shownWhole(text: $0.height, box: Self.commandHeight, bottom: boxBottom, room: room)
            } == true
        let pickedFor = Date().timeIntervalSince(pickedAt)
        switch Launcher.press(row.entry, selected: selected, shownWhole: whole, pickedFor: pickedFor) {
        case .run: run(row)
        case .select: pick(row.id)
        case .ignore: break
        case .open(let session): shell.perform(.openSession(id: session))
        }
    }

    private func run(_ row: LauncherRow) {
        switch row.entry.target {
        case .route(let route): shell.go(route)
        case .action(let action): shell.perform(action)
        case .command(let command):
            shell.launcherOpen = false
            shell.run(command)
        case .terminal(let id):
            windows.frontTerminals.open(id)
            shell.go(.terminals)
        case .project(let id):
            projects.open = id
            shell.go(.projects)
        case .memory(let id, let project):
            brain.show(project)
            brain.toggle(id)
            shell.go(.brain)
        }
    }
}

private struct GroupTitle: View {
    static let height: CGFloat = 30
    let text: String
    var body: some View {
        Text(text).coreFont(size: MacTextSize.meta, weight: .semibold).foregroundStyle(GlassInk.secondary)
            .padding(.horizontal, Space.s2).padding(.bottom, Space.s1)
            .frame(height: Self.height, alignment: .bottomLeading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One row: the shared command row in the group's hue, selected by a pointer that really moves.
private struct Item: View {
    static let height: CGFloat = CoreCommandRow.height
    let row: LauncherRow
    let on: Bool
    let glide: Namespace.ID
    let hover: () -> Void
    let action: () -> Void
    @State private var lastPoint: CGPoint?

    var body: some View {
        Button(action: action) {
            CoreCommandRow(
                symbol: row.entry.symbol, hue: hue, title: row.entry.title, matched: row.matched,
                trailing: row.entry.trailing, key: row.entry.key, on: on, glide: glide)
        }
        .buttonStyle(.plain)
        // Only a pointer that really moves selects: rows scrolling under a still one must not.
        .onContinuousHover { phase in
            guard case .active = phase else {
                lastPoint = nil
                return
            }
            let p = NSEvent.mouseLocation
            if let last = lastPoint, last != p { hover() }
            lastPoint = p
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(row.entry.ask ?? row.entry.trailing)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private var hue: Hue {
        if row.entry.answers { return .amber }
        return row.entry.group == .act ? .slate : .accent
    }
}
