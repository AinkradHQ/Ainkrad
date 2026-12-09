import AinkradUI
import SwiftUI

/// ⌘K: a dimmed window with the launcher near the top. Type to filter; ↑ ↓ move, Return runs, Esc or a click outside
/// closes.
struct LauncherOverlay: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .top) {
                Color.black.opacity(0.16)
                    .contentShape(Rectangle())
                    .onTapGesture { shell.launcherOpen = false }
                LauncherPanel()
                    .padding(.top, g.size.height * 0.12)
                    .coreModalEntrance()
            }
        }
        .ignoresSafeArea()
    }
}

private struct LauncherPanel: View {
    @Environment(ShellModel.self) private var shell
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var typing: Bool

    private var rows: [LauncherRow] { Launcher.rank(Launcher.entries(shell), query: query) }

    var body: some View {
        let rows = rows
        VStack(alignment: .leading, spacing: 0) {
            // ponytail: a bare field; AinkradUI's CoreTextField carries a label and a field surface the launcher
            // does not want. Proposed for AinkradUI as a search-field style.
            TextField("Go to or do anything…", text: $query)
                .textFieldStyle(.plain)
                .coreFont(size: 17)
                .focused($typing)
                .padding(.horizontal, Space.s3)
                .frame(height: 44)
                .onSubmit { run(rows) }
                .onKeyPress(.downArrow) { move(1, rows.count) }
                .onKeyPress(.upArrow) { move(-1, rows.count) }
                .accessibilityLabel("Go to or do anything")
            ScrollViewReader { proxy in
                ScrollView {
                    list(rows)
                }
                .scrollIndicators(.never)
                .scrollTargetBehavior(.viewAligned)
                .frame(height: Self.listHeight(rows))
                .onChange(of: selected) { proxy.scrollTo(selected) }
            }
        }
        .frame(width: 600 - Space.s4)
        .corePanel(radius: Radius.pane, padding: Space.s2)
        .onAppear { typing = true }
        .onChange(of: query) { selected = 0 }
        .coreEscape {
            shell.launcherOpen = false
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Launcher")
    }

    @ViewBuilder private func list(_ rows: [LauncherRow]) -> some View {
        if rows.isEmpty {
            GroupTitle(text: "No match")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { n, row in
                    // Header and row scroll as one unit, so snapping never strands a header.
                    VStack(alignment: .leading, spacing: 0) {
                        if n == 0 || rows[n - 1].entry.group != row.entry.group {
                            GroupTitle(text: row.entry.group.title)
                        }
                        Item(row: row, on: n == selected)
                            .onHover { if $0 { selected = n } }
                            .onTapGesture {
                                selected = n
                                run(rows)
                            }
                    }
                    .id(n)
                }
            }
            .scrollTargetLayout()
        }
    }

    /// The list's height: whole headers and rows from the top, up to 420 pt, so the resting list never cuts a row.
    static func listHeight(_ rows: [LauncherRow], max: CGFloat = 420) -> CGFloat {
        guard !rows.isEmpty else { return GroupTitle.height }
        var height: CGFloat = 0
        for (n, row) in rows.enumerated() {
            let header = n == 0 || rows[n - 1].entry.group != row.entry.group
            let next = (header ? GroupTitle.height : 0) + Item.height
            if height + next > max { break }
            height += next
        }
        return height
    }

    private func move(_ step: Int, _ count: Int) -> KeyPress.Result {
        guard count > 0 else { return .handled }
        selected = (selected + step + count) % count
        return .handled
    }

    private func run(_ rows: [LauncherRow]) {
        guard rows.indices.contains(selected) else { return }
        switch rows[selected].entry.target {
        case .route(let route): shell.go(route)
        case .action(let action): shell.perform(action)
        }
    }
}

private struct GroupTitle: View {
    static let height: CGFloat = 28
    let text: String
    var body: some View {
        Text(text).coreFont(size: MacTextSize.meta, weight: .semibold).foregroundStyle(ShellInk.tertiary)
            .padding(.horizontal, Space.s3).padding(.bottom, Space.s1)
            .frame(height: Self.height, alignment: .bottomLeading)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct Item: View {
    static let height: CGFloat = 36
    let row: LauncherRow
    let on: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: row.entry.symbol).coreFont(size: MacTextSize.meta + 1)
                .foregroundStyle(GlassInk.secondary)
                .frame(width: Space.s6, height: Space.s6)
                .background(GlassInk.well, in: coreShape(Radius.chip))
            title.lineLimit(1)
            Spacer(minLength: Space.s2)
            if !row.entry.key.isEmpty { KeyHint(row.entry.key) }
        }
        .foregroundStyle(on ? GlassInk.primary : GlassInk.secondary)
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .background(on ? GlassInk.selection : .clear, in: coreShape(Radius.control))
        .contentShape(coreShape(Radius.control))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    /// The matched letters in bold.
    private var title: Text {
        var text = AttributedString(row.entry.title)
        let count = text.characters.count
        for i in Set(row.matched) where i < count {
            let at = text.characters.index(text.startIndex, offsetBy: i)
            text[at..<text.characters.index(after: at)].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(text)
    }
}
