import AinkradUI
import SwiftUI

/// The notes drawer (the mockup's `.bdrawer`): All Notes, Today, Recent, Pinned, the folders (closed, the open note's
/// open), Trash. It slides in over the page (⌘\), or the pin docks it beside the page. Right-click a note or a folder
/// for its glass menu; drag a note onto a folder to move it.
struct LoreDrawer: View {
    let width: LoreWidth
    @Environment(LoreModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    row(LoreSymbol.all, "All Notes", on: model.place == .all && model.shelfFilter == .all) {
                        model.showAll(.all)
                    }
                    if let today = model.writing.first(where: \.isToday) {
                        row(
                            LoreSymbol.today, "Today", trailing: Date.now.formatted(.dateTime.weekday().day()),
                            on: model.place == .page && model.currentID == today.id
                        ) { model.openToday() }
                    }
                    if model.recent.count > 1 {
                        heading("Recent")
                        ForEach(model.recent.filter { $0.id != model.currentID }.prefix(3)) { note in
                            LoreNoteRow(note: note, symbol: LoreSymbol.note)
                        }
                    }
                    if !model.pinned.isEmpty {
                        heading("Pinned")
                        ForEach(model.pinned) { note in LoreNoteRow(note: note, symbol: LoreSymbol.pin) }
                    }
                    folders
                }
                .padding(.bottom, Space.s2)
            }
            .scrollIndicators(.never)
            row(
                LoreSymbol.trash, "Trash", trailing: model.trash.isEmpty ? "" : "\(model.trash.count)",
                on: model.place == .trash
            ) { model.showTrash() }
        }
        .padding(EdgeInsets(top: Space.s2h, leading: Space.s2, bottom: Space.s2, trailing: Space.s2))
        .frame(maxHeight: .infinity, alignment: .top)
        .coreIsland()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Notes")
    }

    private var header: some View {
        HStack(spacing: Space.s1h) {
            Text("Notes").coreFont(size: MacTextSize.title, weight: .semibold)
            Text("\(model.writing.count)").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            Spacer(minLength: 0)
            if width != .narrow {
                CoreIconButton(
                    symbol: LoreSymbol.pin,
                    label: model.drawerPinned ? "Unpin: slide the drawer away" : "Keep open beside the page",
                    selected: model.drawerPinned
                ) { model.togglePin() }
            }
            if !model.drawerPinned || width == .narrow {
                CoreIconButton(symbol: "xmark", label: "Close (esc)") { model.drawerShown = false }
            }
        }
        .frame(height: MacSize.controlLg + Space.s1)
        .padding(.leading, Space.s2)
        .padding(.bottom, Space.s1h)
    }

    @ViewBuilder private var folders: some View {
        HStack {
            heading("Folders")
            Spacer(minLength: 0)
            CoreIconButton(symbol: "plus", label: "New Folder") { model.startNewFolder() }
                .scaleEffect(0.86)
                .padding(.top, Space.s2)
        }
        ForEach(model.folders) { folder in
            LoreFolderRow(folder: folder)
            if model.openFolders.contains(folder.id), !folder.isDaily {
                let notes = model.notes(in: folder.id)
                if notes.isEmpty {
                    HStack(spacing: Space.s1) {
                        Text("No notes yet ·").foregroundStyle(GlassInk.tertiary)
                        Button("New Note") { model.newNote(in: folder.id) }.buttonStyle(.plain)
                            .foregroundStyle(GlassInk.secondary).underline()
                    }
                    .coreFont(size: MacTextSize.detail)
                    .padding(.leading, LoreLayout.leaf)
                    .frame(height: LoreLayout.row)
                } else {
                    ForEach(notes) { note in LoreNoteRow(note: note, symbol: nil) }
                }
            }
        }
        if model.renamingFolder == LoreModel.newFolderID {
            LoreFolderField(symbol: "folder", initial: "Untitled folder")
        }
        // The notes in no folder come after the folders (guide 2.3).
        unfiled
    }

    /// The notes in no folder, as a group that opens like a folder.
    @ViewBuilder private var unfiled: some View {
        let open = model.openFolders.contains(LoreModel.unfiledID)
        Button {
            model.toggleFolder(LoreModel.unfiledID)
        } label: {
            LoreRowLabel(
                symbol: "tray", title: "Notes", trailing: model.unfiled.isEmpty ? "" : "\(model.unfiled.count)",
                on: model.place == .all && model.shelfFilter == .unfiled, chevron: open,
                drop: model.dropTarget == LoreModel.unfiledID)
        }
        .buttonStyle(.plain)
        .help("Notes in no folder")
        // A note dropped here leaves its folder.
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first, model.note(id) != nil else { return false }
            model.move(id, to: nil)
            return true
        } isTargeted: { over in
            model.dropTarget =
                over ? LoreModel.unfiledID : (model.dropTarget == LoreModel.unfiledID ? nil : model.dropTarget)
        }
        .coreContextMenu {
            [CoreDropdownItem("New Note Here", symbol: "plus") { model.newNote(in: LoreModel.topLevel) }]
        }
        if open {
            ForEach(model.unfiled) { note in LoreNoteRow(note: note, symbol: nil) }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).coreFont(size: MacTextSize.detail, weight: .semibold).foregroundStyle(GlassInk.tertiary)
            .padding(.horizontal, Space.s2).padding(.top, Space.s3h).padding(.bottom, Space.s1)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(
        _ symbol: String, _ title: String, trailing: String = "", on: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            LoreRowLabel(symbol: symbol, title: title, trailing: trailing, on: on)
        }
        .buttonStyle(.plain)
    }
}

/// One drawer row's look: a glyph, the title, quiet words at the right; the selection fill when on, a well on hover.
struct LoreRowLabel: View {
    let symbol: String?
    let title: String
    var trailing = ""
    var on = false
    var chevron: Bool?
    var drop = false
    /// The space before the title; a note in an open folder starts under the folder's name.
    var indent: CGFloat?
    @State private var hover = false

    var body: some View {
        HStack(spacing: Space.s2) {
            if let chevron {
                Image(systemName: "chevron.right").coreFont(size: MacTextSize.meta, weight: .semibold)
                    .rotationEffect(.degrees(chevron ? 90 : 0)).frame(width: Space.s3).padding(.trailing, -Space.s1)
                    .foregroundStyle(GlassInk.tertiary)
            }
            if let symbol {
                Image(systemName: symbol).coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.tertiary)
                    .frame(width: Space.s4)
            }
            Text(title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if !trailing.isEmpty {
                Text(trailing).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary).monospacedDigit()
            }
        }
        .coreFont(size: MacTextSize.body, weight: on ? .medium : .regular)
        .foregroundStyle(on || hover ? GlassInk.primary : GlassInk.secondary)
        .padding(.horizontal, Space.s2)
        .padding(.leading, indent ?? (symbol == nil && chevron == nil ? LoreLayout.leaf - Space.s2 : 0))
        .frame(height: LoreLayout.row)
        .background(
            on || drop ? GlassInk.selection : hover ? GlassInk.well : .clear, in: coreShape(Radius.chip)
        )
        .contentShape(coreShape(Radius.chip))
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// A note in the drawer: a click opens it, a drag carries it to a folder, a right-click has its menu.
struct LoreNoteRow: View {
    let note: NoteItem
    let symbol: String?
    @Environment(LoreModel.self) private var model
    @State private var moving = false
    /// Keyboard focus (Tab): the row ⌘⌫ moves to Trash.
    @FocusState private var focused: Bool

    var body: some View {
        Button {
            model.open(note.id)
        } label: {
            LoreRowLabel(
                symbol: symbol, title: note.title, on: model.place == .page && model.currentID == note.id)
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onChange(of: focused) { model.focus(note.id, focused) }
        .draggable(note.id) {
            Label(note.title, systemImage: LoreSymbol.note).coreFont(size: MacTextSize.body)
                .padding(.horizontal, Space.s2).frame(height: LoreLayout.row).coreFrame(radius: Radius.chip)
        }
        .coreContextMenu { menu }
        .background(alignment: .trailing) {
            CoreDropdown(items: moveItems, isPresented: $moving) { Color.clear.frame(width: 1, height: 1) }
                .allowsHitTesting(false)
        }
        .help(note.title)
    }

    private var menu: [CoreDropdownItem] {
        [
            CoreDropdownItem("Open", symbol: LoreSymbol.note, note: "↩") { model.open(note.id) },
            CoreDropdownItem("Rename", symbol: "pencil") { model.rename(note.id) },
            CoreDropdownItem("Move to Folder…", symbol: "folder") { moving = true },
            CoreDropdownItem(note.pinned ? "Unpin" : "Pin", symbol: LoreSymbol.pin) { model.togglePin(note.id) },
            CoreDropdownItem("Duplicate", symbol: "plus.square.on.square") { model.duplicate(note.id) },
            CoreDropdownItem("Copy Link", symbol: "link", note: "[[\(note.title)]]") { model.copyLink(note.id) },
            CoreDropdownItem("Move to Trash", symbol: LoreSymbol.trash, destructive: true) {
                model.trashNote(note.id)
            },
        ]
    }

    private var moveItems: [CoreDropdownItem] {
        // Notes (no folder) first, then the folders; never Templates.
        [
            CoreDropdownItem(
                "Notes", id: LoreModel.unfiledID, symbol: "tray", enabled: note.folderID != nil,
                checked: note.folderID == nil
            ) { model.move(note.id, to: nil) }
        ]
            + model.folders.filter { !$0.isTemplates }.map { folder in
                CoreDropdownItem(
                    folder.name, id: folder.id, symbol: folder.symbol, enabled: folder.id != note.folderID,
                    checked: folder.id == note.folderID
                ) { model.move(note.id, to: folder.id) }
            } + [CoreDropdownItem("New Folder…", symbol: "folder.badge.plus") { model.startNewFolder() }]
    }
}

/// A folder in the drawer: a click opens or closes it, a note dropped on it moves there, a right-click has its menu.
struct LoreFolderRow: View {
    let folder: NoteFolder
    @Environment(LoreModel.self) private var model

    var body: some View {
        if model.renamingFolder == folder.id {
            LoreFolderField(symbol: folder.symbol, initial: folder.name)
        } else {
            Button {
                if folder.isDaily { model.showAll(.today) } else { model.toggleFolder(folder.id) }
            } label: {
                LoreRowLabel(
                    symbol: folder.symbol, title: folder.name, trailing: count,
                    on: model.shelfShows(folder),
                    chevron: folder.isDaily ? nil : model.openFolders.contains(folder.id),
                    drop: model.dropTarget == folder.id)
            }
            .buttonStyle(.plain)
            // A note's id, dragged from another row; text from elsewhere names no note and moves nothing.
            .dropDestination(for: String.self) { items, _ in
                guard let id = items.first, model.note(id) != nil else { return false }
                model.move(id, to: folder.id)
                return true
            } isTargeted: { over in
                model.dropTarget = over ? folder.id : (model.dropTarget == folder.id ? nil : model.dropTarget)
            }
            .coreContextMenu { menu }
        }
    }

    private var count: String {
        let n = model.notes(in: folder.id).count
        return n == 0 ? "" : "\(n)"
    }

    private var menu: [CoreDropdownItem] {
        // Daily holds day notes only: Today's Note there, not a plain note.
        var items = [
            folder.isDaily
                ? CoreDropdownItem("Today’s Note", symbol: LoreSymbol.today, note: LoreKey.today.keys) {
                    model.openToday()
                }
                : CoreDropdownItem("New Note in “\(folder.name)”", symbol: "plus") { model.newNote(in: folder.id) },
            CoreDropdownItem("New Folder", symbol: "folder.badge.plus") { model.startNewFolder() },
            CoreDropdownItem("Rename", symbol: "pencil") { model.renamingFolder = folder.id },
        ]
        if folder.kind == nil {
            items.append(
                CoreDropdownItem("Delete Folder…", symbol: LoreSymbol.trash, destructive: true) {
                    model.sheet = .deleteFolder(folder.id)
                })
        }
        return items
    }
}

/// The inline field of a folder being named: Return keeps the name, Esc leaves it.
struct LoreFolderField: View {
    let symbol: String
    let initial: String
    @Environment(LoreModel.self) private var model
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Space.s2) {
            Image(systemName: symbol).foregroundStyle(GlassInk.tertiary).frame(width: Space.s4)
            TextField("Folder name", text: $name).textFieldStyle(.plain).focused($focused)
                .onSubmit { model.commitFolderName(name) }
        }
        .coreFont(size: MacTextSize.body)
        .padding(.horizontal, Space.s2)
        .frame(height: LoreLayout.row)
        .coreFieldSurface(focused: true, radius: Radius.chip)
        .onAppear {
            name = initial
            focused = true
        }
    }
}

extension LoreModel {
    /// All Notes is showing this folder's notes: its drawer row is lit. Daily is `.today`'s tile too.
    func shelfShows(_ folder: NoteFolder) -> Bool {
        place == .all && (shelfFilter == .folder(folder.id) || (folder.isDaily && shelfFilter == .today))
    }
}
