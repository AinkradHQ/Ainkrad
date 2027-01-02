import AinkradUI
import SwiftUI

/// All Notes (the mockup's shelf): the header (counts, search ⌥⌘F, New Note), the filter tiles (All, Today, Pinned,
/// each folder), then the Today shelf (today's card wide, then the pinned notes) and one shelf per folder; or, while
/// searching, the notes that match. A card presses, then the page rises in with its note.
struct LoreShelf: View {
    let width: LoreWidth
    @Environment(LoreModel.self) private var model
    @FocusState private var searching: Bool
    @State private var room: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s5) {
                header
                filters
                content.id(model.rise)
            }
            .padding(EdgeInsets(top: Space.s3, leading: Space.s2, bottom: Space.s6, trailing: Space.s2))
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width - Space.s4
            } action: {
                room = $0
            }
        }
        .scrollIndicators(.never)
        .task(id: model.todayID) { if let id = model.todayID { await model.loadBody(id) } }
        .background { keys }
    }

    private var daily: String { model.dailyFolder?.name ?? LoreWords.daily }

    private var columns: Int { coreTileColumns(fitting: room, minimum: LoreLayout.card) }

    private var header: some View {
        // Narrow, the header takes two rows: the button stays on the first, clear of the floating drawer.
        HStack(alignment: width == .narrow ? .top : .center, spacing: Space.s2) {
            if !model.drawerPinned || width == .narrow { LoreDrawerButton() }
            CoreGalleryHeader(
                "All Notes",
                subtitle:
                    "\(LoreWords.notes(model.writing.count)) · \(LoreWords.folders(model.folders.count))"
            ) {
                CoreSearchField(
                    "Search notes", text: Binding(get: { model.shelfQuery }, set: { model.searchShelf($0) }),
                    keys: LoreKey.findAll.keys, focus: $searching, height: MacSize.controlLg)
            } action: {
                NewNoteButton()
            }
        }
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.half) {
                // All counts every note once: Daily, Notes (no folder) and each folder add up to it.
                tile("All", count: model.writing.count, .all)
                tile(daily, count: model.notes(in: model.dailyFolder?.id ?? "").count, .today)
                tile("Pinned", count: model.pinned.count, .pinned)
                if !model.unfiled.isEmpty { tile("Notes", count: model.unfiled.count, .unfiled) }
                ForEach(model.folders.filter { !$0.isDaily }) { folder in
                    tile(folder.name, count: model.notes(in: folder.id).count, .folder(folder.id))
                }
            }
            .padding(Space.s1)
            .coreIsland(radius: Radius.cardMac)
        }
        .scrollIndicators(.never)
        .scrollClipDisabled()
    }

    private func tile(_ title: String, count: Int, _ filter: LoreModel.ShelfFilter) -> some View {
        AppFilterTile(title: title, count: count, on: model.shelfFilter == filter, key: "") { model.pick(filter) }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if !model.shelfQuery.isEmpty {
            searchResults
        } else {
            switch model.shelfFilter {
            case .all:
                let today = model.writing.first(where: \.isToday)
                shelf(
                    "Today", sub: "\(Date.now.formatted(.dateTime.weekday().day().month())) · and pinned",
                    cards: (today.map { [($0, true)] } ?? []) + model.pinned.map { ($0, false) }, add: nil)
                let loose = model.unfiled.filter { !$0.pinned && !$0.isToday }
                if !loose.isEmpty {
                    shelf(
                        "Notes", sub: "\(LoreWords.notes(model.unfiled.count)) · in no folder",
                        cards: loose.map { ($0, false) }, add: LoreModel.topLevel)
                }
                ForEach(model.folders.filter { $0.kind == nil && !model.notes(in: $0.id).isEmpty }) { folder in
                    let notes = model.notes(in: folder.id).filter { !$0.pinned }
                    if !notes.isEmpty {
                        shelf(
                            folder.name, sub: LoreWords.notes(model.notes(in: folder.id).count),
                            cards: notes.map { ($0, false) }, add: folder.id)
                    }
                }
            case .today:
                let days = model.notes(in: model.dailyFolder?.id ?? "")
                shelf(daily, sub: LoreWords.notes(days.count), cards: days.map { ($0, $0.isToday) }, add: nil)
            case .pinned:
                filtered("Pinned", model.pinned, folder: nil)
            case .unfiled:
                filtered("Notes", model.unfiled, folder: LoreModel.topLevel)
            case .folder(let id) where model.folder(id)?.isDaily == true:
                // Daily has its own tile; it makes day notes only, so it offers no +.
                let days = model.notes(in: id)
                shelf(daily, sub: LoreWords.notes(days.count), cards: days.map { ($0, $0.isToday) }, add: nil)
            case .folder(let id):
                filtered(model.folder(id)?.name ?? "Folder", model.notes(in: id), folder: id)
            }
        }
    }

    @ViewBuilder private func filtered(_ name: String, _ notes: [NoteItem], folder: String?) -> some View {
        if notes.isEmpty {
            CoreStateCard(
                symbol: "folder", title: "No notes in \(name) yet",
                line: "New notes made here go into this folder. You can also drag notes onto it in the drawer.",
                primary: folder.map { id in CoreAction("New Note in \(name)") { model.newNote(in: id) } }
            )
            .frame(maxWidth: LoreLayout.emptyCard)
            .padding(Space.s3)
            .coreIsland()
            .frame(maxWidth: .infinity)
            .padding(.top, Space.s8 + Space.s8)
        } else {
            shelf(name, sub: LoreWords.notes(notes.count), cards: notes.map { ($0, false) }, add: folder)
        }
    }

    @ViewBuilder private var searchResults: some View {
        if model.shelfHits.isEmpty, model.shelfSearching {
            Text("Searching…").coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                .padding(Space.s2)
        } else if model.shelfHits.isEmpty {
            CoreStateCard(
                symbol: "magnifyingglass", title: "No notes match “\(model.shelfQuery)”",
                line: "Lore searched every title and every line of text.",
                secondary: CoreAction("Clear Search") { model.searchShelf("") },
                primary: CoreAction("Create “\(model.shelfQuery)”") { model.create(titled: model.shelfQuery) }
            )
            .frame(maxWidth: LoreLayout.emptyCard)
            .padding(Space.s3)
            .coreIsland()
            .frame(maxWidth: .infinity)
            .padding(.top, Space.s8 + Space.s8)
        } else {
            VStack(alignment: .leading, spacing: Space.s2) {
                shelfHead(
                    LoreWords.notes(model.shelfHits.count), sub: "match “\(model.shelfQuery)” in titles and text",
                    add: nil)
                CoreTileGrid(minimum: LoreLayout.card, columns: columns) {
                    ForEach(model.shelfHits) { hit in
                        LoreCard(note: hit.note, wide: false, line: hit)
                    }
                }
            }
        }
    }

    private func shelf(_ title: String, sub: String, cards: [(NoteItem, Bool)], add: String?) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            shelfHead(title, sub: sub, add: add)
            SpanRows(cards: cards, columns: columns)
        }
    }

    private func shelfHead(_ title: String, sub: String, add: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Text(title).coreFont(size: MacTextSize.title, weight: .semibold).accessibilityAddTraits(.isHeader)
            Text(sub).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
            Spacer(minLength: 0)
            if let add {
                CoreIconButton(symbol: "plus", label: "New note in \(title)") { model.newNote(in: add) }
            }
        }
        .padding(.horizontal, Space.s1)
        .frame(minHeight: MacSize.controlLg + Space.s1)
    }

    private var keys: some View {
        Button("Search Notes") { searching = true }.keyboardShortcut(LoreKey.findAll.shortcut)
            .coreHiddenShortcuts(active: true)
    }
}

/// A shelf's cards in rows of `columns`; a wide card (today's) takes two.
private struct SpanRows: View {
    let cards: [(NoteItem, Bool)]
    let columns: Int

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: Space.s3, verticalSpacing: Space.s3) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(row, id: \.0.id) { note, wide in
                        LoreCard(note: note, wide: wide, line: nil).gridCellColumns(wide && columns > 1 ? 2 : 1)
                    }
                    let used = row.reduce(0) { $0 + ($1.1 && columns > 1 ? 2 : 1) }
                    ForEach(0..<max(0, columns - used), id: \.self) { _ in Color.clear.frame(height: 1) }
                }
            }
        }
    }

    private var rows: [[(NoteItem, Bool)]] {
        var rows: [[(NoteItem, Bool)]] = [[]]
        var used = 0
        for card in cards {
            let span = card.1 && columns > 1 ? 2 : 1
            if used + span > columns {
                rows.append([])
                used = 0
            }
            rows[rows.count - 1].append(card)
            used += span
        }
        return rows.filter { !$0.isEmpty }
    }
}

/// One note card (the mockup's `.ncard`): when, its title, three preview lines (today's: its first three checklist
/// items), and its checklist and linked chips. It lifts on hover; a click presses it and opens the note.
struct LoreCard: View {
    let note: NoteItem
    let wide: Bool
    let line: NoteHit?
    @Environment(LoreModel.self) private var model
    /// Keyboard focus (Tab): the card ⌘⌫ moves to Trash.
    @FocusState private var focused: Bool

    var body: some View {
        Button {
            model.openCard(note.id)
        } label: {
            VStack(alignment: .leading, spacing: Space.s1) {
                HStack(spacing: Space.s1h) {
                    if note.isToday {
                        CoreChip("Today", symbol: LoreSymbol.today, compact: true)
                    } else if note.pinned, line == nil {
                        CoreChip("Pinned", symbol: LoreSymbol.pin, compact: true)
                    } else if line != nil, let folder = model.folder(note.folderID) {
                        Text(folder.name).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                    }
                    Spacer(minLength: 0)
                    Text(LoreWords.when(note.updatedAt)).coreFont(size: MacTextSize.meta)
                        .foregroundStyle(GlassInk.tertiary)
                }
                .frame(minHeight: Space.s5 + Space.half)
                Text(note.title).coreFont(size: MacTextSize.title, weight: .semibold).lineLimit(1)
                    .padding(.top, Space.s1)
                detail
                Spacer(minLength: Space.s2)
                HStack(spacing: Space.s1h) {
                    if let tasks = note.tasks {
                        CoreChip("\(tasks.done) of \(tasks.total)", symbol: "checklist", compact: true)
                    }
                    if note.linkedCount > 0 { CoreChip("\(note.linkedCount) linked", symbol: "link", compact: true) }
                }
                .frame(minHeight: MacSize.chip)
            }
            .foregroundStyle(GlassInk.primary)
            .padding(EdgeInsets(top: Space.s3, leading: Space.s3h, bottom: Space.s3, trailing: Space.s3h))
            .frame(maxWidth: .infinity, minHeight: LoreLayout.cardHeight, alignment: .topLeading)
            .coreIsland()
            .coreHoverLift(radius: Radius.pane)
        }
        .buttonStyle(CoreQuietPressStyle())
        .focused($focused)
        .onChange(of: focused) { model.focus(note.id, focused) }
        .scaleEffect(model.opening == note.id ? 0.97 : 1)
        .animation(Motion.out(0.16), value: model.opening)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var detail: some View {
        if wide, let body = model.bodies[note.id] {
            VStack(alignment: .leading, spacing: Space.s1) {
                ForEach(Array(LoreMarkdown.tasks(body, limit: 3).enumerated()), id: \.offset) { _, task in
                    HStack(spacing: Space.s2) {
                        CoreCheckMark(on: task.done)
                        Text(
                            task.text.replacingOccurrences(of: "[[", with: "").replacingOccurrences(of: "]]", with: "")
                        )
                        .foregroundStyle(task.done ? GlassInk.tertiary : GlassInk.secondary).lineLimit(1)
                    }
                }
            }
            .coreFont(size: MacTextSize.detail)
        } else if let line {
            Text(CoreCommandRow.marked(line.snippet, line.marks)).coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.secondary).lineLimit(3)
        } else {
            Text(note.preview).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
