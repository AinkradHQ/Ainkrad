import AinkradUI
import AppKit
import SwiftUI

/// Lore's ⌘K (the mockup's `.kpal`): recent notes and the actions when empty; typing searches every title and line in
/// Core, each hit with its matched line and folder, then Create note “…” (⌘↩); nothing found offers Create (selected)
/// and Search Trash too. ↑ ↓ move, ↩ opens, Esc closes. It opens in place (pop, 160 ms).
struct LorePalette: View {
    let width: LoreWidth
    @Environment(LoreModel.self) private var model

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                Scrim(opacity: Scrim.popup) { model.paletteQuery = nil }
                LorePalettePanel()
                    .frame(width: min(LoreLayout.palette, proxy.size.width - Space.s4 * 2))
                    .padding(.top, width == .narrow ? Space.s6 : Space.s8 * 3)
                    .coreModalEntrance()
            }
        }
    }
}

/// One row of ⌘K: what it shows and what Return does.
struct LorePaletteRow: Identifiable {
    enum Group: String {
        case recent = "Recent"
        case notes = "Notes"
        case actions = "Actions"
        case none = ""
    }
    let id: String
    let group: Group
    let symbol: String
    let title: String
    var detail: String?
    var marks: [Range<Int>] = []
    var trailing = ""
    var key = ""
    let run: @MainActor () -> Void
}

private struct LorePalettePanel: View {
    @Environment(LoreModel.self) private var model
    @State private var selected = 0
    @Namespace private var glide
    @FocusState private var typing: Bool

    private var query: String { model.paletteQuery ?? "" }

    var body: some View {
        let rows = rows
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s2h) {
                Image(systemName: "magnifyingglass").coreFont(size: MacTextSize.title).foregroundStyle(
                    GlassInk.tertiary)
                TextField(
                    "Search notes",  // A field that commits as it goes away mustn't open ⌘K again.
                    text: Binding(get: { query }, set: { if model.paletteQuery != nil { model.searchPalette($0) } }),
                    prompt: Text("Go to a note, search, or create one").foregroundStyle(GlassInk.tertiary)
                )
                .textFieldStyle(.plain)
                .coreFont(size: MacTextSize.large - 3)
                .focused($typing)
                .onSubmit { run(rows) }
                .onKeyPress(.downArrow) { move(1, rows.count) }
                .onKeyPress(.upArrow) { move(-1, rows.count) }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.held == .command else { return .ignored }
                    model.create(titled: query)
                    return .handled
                }
                if !query.isEmpty, !model.paletteHits.isEmpty {
                    Text(LoreWords.notes(model.paletteHits.count)).coreFont(size: MacTextSize.meta)
                        .foregroundStyle(GlassInk.tertiary)
                }
            }
            .padding(.horizontal, Space.s3)
            .frame(height: Space.s8 + Space.s3)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if !query.isEmpty, model.paletteHits.isEmpty {
                        Text(model.paletteSearching ? "Searching…" : "No notes match “\(query)”, in titles or text.")
                            .coreFont(size: MacTextSize.body)
                            .foregroundStyle(GlassInk.secondary).padding(Space.s2)
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { n, row in
                        if row.group != .none, n == 0 || rows[n - 1].group != row.group {
                            Text(row.group.rawValue).coreFont(size: MacTextSize.meta, weight: .semibold)
                                .foregroundStyle(GlassInk.tertiary).padding(.horizontal, Space.s2)
                                .padding(.top, Space.s2).padding(.bottom, Space.half)
                        }
                        Button {
                            selected = n
                            run(rows)
                        } label: {
                            CoreCommandRow(
                                symbol: row.symbol, title: row.title, detail: row.detail, marks: row.marks,
                                trailing: row.trailing, key: row.key, tile: false, on: n == selected, glide: glide)
                        }
                        .buttonStyle(.plain)
                        .onHover { if $0 { selected = n } }
                    }
                }
                .padding(.horizontal, Space.s1h)
                .coreAnimation(Motion.out(Motion.hover), value: selected)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: LoreLayout.paletteList)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s4) {
                hint("↑↓", "move")
                hint("↩", "open")
                hint("⌘↩", "create")
                hint("esc", "close")
            }
            .coreFont(size: MacTextSize.meta)
            .foregroundStyle(GlassInk.tertiary)
            .padding(.horizontal, Space.s3)
            .frame(height: Space.s8 + Space.s1)
        }
        .coreIsland(radius: Radius.pane)
        .onAppear { typing = true }
        .onChange(of: query) { selected = 0 }
        .onChange(of: model.paletteHits.map(\.id)) { selected = 0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Go to a note or search")
    }

    private func hint(_ keys: String, _ words: String) -> some View {
        HStack(spacing: Space.s1) {
            CoreKeycap(keys)
            Text(words)
        }
    }

    private func move(_ step: Int, _ count: Int) -> KeyPress.Result {
        guard count > 0 else { return .handled }
        selected = (selected + step + count) % count
        return .handled
    }

    private func run(_ rows: [LorePaletteRow]) {
        guard rows.indices.contains(selected) else { return }
        let row = rows[selected]
        model.paletteQuery = nil
        row.run()
    }

    private var rows: [LorePaletteRow] {
        let words = query.trimmingCharacters(in: .whitespaces)
        if words.isEmpty {
            let recent = model.recent.map { note in
                LorePaletteRow(
                    id: note.id, group: .recent, symbol: note.isToday ? LoreSymbol.today : LoreSymbol.note,
                    title: note.title, detail: note.preview.isEmpty ? nil : note.preview,
                    trailing: note.isToday ? "Today" : model.folder(note.folderID)?.name ?? ""
                ) { model.open(note.id) }
            }
            return recent + [
                LorePaletteRow(id: "new", group: .actions, symbol: "plus", title: "New Note", key: "⌘N") {
                    model.newNote()
                },
                LorePaletteRow(id: "all", group: .actions, symbol: LoreSymbol.all, title: "All Notes") {
                    model.showAll(.all)
                },
                LorePaletteRow(id: "trash", group: .actions, symbol: LoreSymbol.trash, title: "Trash") {
                    model.showTrash()
                },
            ]
        }
        let create = LorePaletteRow(
            id: "create", group: model.paletteHits.isEmpty ? .none : .actions, symbol: "plus",
            title: "Create note “\(words)”",
            detail: model.paletteHits.isEmpty
                ? "In \(model.folder(model.newNoteFolder)?.name ?? LoreWords.topLevel)" : nil,
            key: model.paletteHits.isEmpty ? "↩" : "⌘↩"
        ) { model.create(titled: words) }
        guard !model.paletteHits.isEmpty else {
            // No answer yet: Return must not make a note that may be there already.
            if model.paletteSearching { return [] }
            var rows = [create]
            if !model.paletteSearchedTrash, !model.trash.isEmpty {
                rows.append(
                    LorePaletteRow(
                        id: "trash", group: .none, symbol: LoreSymbol.trash, title: "Search Trash too",
                        detail: "\(LoreWords.notes(model.trash.count)) in Trash"
                    ) { [model] in
                        model.paletteQuery = words
                        model.searchPalette(words, trash: true)
                    })
            }
            return rows
        }
        return model.paletteHits.map { hit in
            LorePaletteRow(
                id: hit.id, group: .notes, symbol: hit.note.isToday ? LoreSymbol.today : LoreSymbol.note,
                title: hit.note.title, detail: hit.snippet, marks: hit.marks,
                trailing: hit.note.deletedAt != nil ? "Trash" : model.folder(hit.note.folderID)?.name ?? ""
            ) { hit.note.deletedAt != nil ? model.showTrash() : model.open(hit.note.id) }
        } + [create]
    }
}
