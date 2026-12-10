import AinkradUI
import AppKit
import SwiftUI

/// ⌘K: a dimmed window with the launcher near the top. Type to filter; ↑ ↓ move, Return runs, Esc or a click outside
/// closes.
struct LauncherOverlay: View {
    @Environment(ShellModel.self) private var shell

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .top) {
                Scrim(opacity: 0.16) { shell.launcherOpen = false }
                LauncherPanel()
                    .padding(.top, g.size.height * 0.12)
                    .coreModalEntrance()
            }
        }
        .ignoresSafeArea()
    }
}

/// The launcher, as the old Core app drew it: the A mark and a large field, then the rows, each an icon tile, its title
/// (the matched letters in the accent) and its keys, with one highlight that glides between rows; hints at the foot.
private struct LauncherPanel: View {
    @Environment(ShellModel.self) private var shell
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var query = ""
    @State private var selected = 0
    /// When the keyboard last moved the selection: rows scrolling under a still pointer must not take it back.
    @State private var keyAt = Date.distantPast
    @Namespace private var glide
    @FocusState private var typing: Bool

    private var rows: [LauncherRow] { Launcher.rank(Launcher.entries(shell), query: query) }

    var body: some View {
        let rows = rows
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s3) {
                Image("AinkradMark").resizable().scaledToFit().frame(width: 22, height: 22)
                    .accessibilityHidden(true)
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
                .onSubmit { run(rows) }
                .onKeyPress(.downArrow) { move(1, rows.count) }
                .onKeyPress(.upArrow) { move(-1, rows.count) }
                .accessibilityLabel("Go to or do anything")
            }
            .padding(.horizontal, Space.s4)
            .frame(height: Self.fieldHeight)
            ScrollViewReader { proxy in
                ScrollView {
                    list(rows).padding(.horizontal, Space.s2)
                }
                .scrollIndicators(.never)
                .frame(height: Self.listHeight(rows))
                .onChange(of: selected) {
                    guard Date().timeIntervalSince(keyAt) < 0.3 else { return }
                    withAnimation(reduce ? nil : Motion.out(Motion.ui)) { proxy.scrollTo(selected) }
                }
            }
            footer
        }
        .frame(width: 640)
        .coreFrame(radius: Radius.pane + Space.s1)
        .onAppear { typing = true }
        .onChange(of: query) { selected = 0 }
        .coreEscape {
            shell.launcherOpen = false
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Launcher")
    }

    static let fieldHeight: CGFloat = 60

    @ViewBuilder private func list(_ rows: [LauncherRow]) -> some View {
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
                        Item(row: row, on: n == selected, glide: glide) {
                            if Date().timeIntervalSince(keyAt) > 0.3 { selected = n }
                        } action: {
                            selected = n
                            run(rows)
                        }
                    }
                    .id(n)
                }
            }
            .coreAnimation(Motion.out(Motion.hover), value: selected)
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

    private func move(_ step: Int, _ count: Int) -> KeyPress.Result {
        guard count > 0 else { return .handled }
        keyAt = Date()
        selected = (selected + step + count) % count
        return .handled
    }

    private func run(_ rows: [LauncherRow]) {
        guard rows.indices.contains(selected) else { return }
        switch rows[selected].entry.target {
        case .route(let route): shell.go(route)
        case .action(let action): shell.perform(action)
        case .command(let command):
            shell.launcherOpen = false
            shell.run(command)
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

/// One row: its icon tile in the group's hue, the title with the matched letters in the accent, its keys.
private struct Item: View {
    static let height: CGFloat = MacSize.controlLg + Space.s3
    let row: LauncherRow
    let on: Bool
    let glide: Namespace.ID
    let hover: () -> Void
    let action: () -> Void
    @Environment(\.corePalette) private var palette
    @State private var lastPoint: CGPoint?

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s3) {
                IconTile(row.entry.symbol, hue: hue, size: MacSize.controlLg - Space.s1, bounce: false)
                title.lineLimit(1)
                Spacer(minLength: Space.s2)
                if !row.entry.key.isEmpty { CoreKeycap(row.entry.key) }
            }
            .foregroundStyle(GlassInk.primary)
            .padding(.horizontal, Space.s2)
            .frame(height: Self.height)
            // One quiet fill that glides between rows, no outline.
            .background { CoreSelectionFill(selected: on, id: "selection", glide: glide) }
            .contentShape(coreShape(Radius.control))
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
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private var hue: Hue {
        if case .action(.answer) = row.entry.target { return .amber }
        return row.entry.group == .act ? .slate : .accent
    }

    /// The matched letters in bold, in the accent.
    private var title: some View {
        var text = AttributedString(row.entry.title)
        let count = text.characters.count
        for i in Set(row.matched) where i < count {
            let at = text.characters.index(text.startIndex, offsetBy: i)
            let range = at..<text.characters.index(after: at)
            text[range].inlinePresentationIntent = .stronglyEmphasized
            text[range].foregroundColor = palette.accent.ink
        }
        return Text(text).coreFont(size: MacTextSize.headline, weight: .medium)
    }
}
