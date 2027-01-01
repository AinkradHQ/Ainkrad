import AinkradUI
import SwiftUI

/// Lore's sheets: each confirms one thing (restore a version, delete forever, empty Trash, delete a folder), the
/// overlap's pick, and the keyboard shortcuts.
struct LoreSheetView: View {
    let sheet: LoreModel.Sheet
    @Environment(LoreModel.self) private var model

    var body: some View {
        switch sheet {
        case .restoreVersion(let n):
            let when = model.versions.first { $0.n == n }.map { LoreWords.versionTime($0.at) } ?? "then"
            confirm(
                "Restore the version from \(when)?",
                "The note goes back to how it was then. Today’s version stays in History, so you can undo this.",
                action: CoreAction("Restore", key: .primary) { model.restoreVersion(n) }, danger: false)
        case .deleteForever(let id):
            confirm(
                "Delete “\(model.trash.first { $0.id == id }?.title ?? "the note")” forever?",
                "It is removed from Core and every device. This can’t be undone.",
                action: CoreAction("Delete Forever", key: .command) { model.deleteForever(id) }, danger: true)
        case .emptyTrash:
            confirm(
                "Empty Trash?",
                "The \(LoreWords.notes(model.trash.count)) in Trash are removed from Core and every device. This can’t be undone.",
                action: CoreAction("Empty Trash", key: .command) { model.emptyTrash() }, danger: true)
        case .deleteFolder(let id):
            let folder = model.folder(id)
            let count = model.notes(in: id).count
            confirm(
                "Delete the folder “\(folder?.name ?? "")”?",
                (count == 0
                    ? "It has no notes." : "Its \(LoreWords.notes(count)) move to Trash, where you can restore them.")
                    + " The folder itself is removed.",
                action: CoreAction("Delete Folder", key: .command) { model.deleteFolder(id) }, danger: true)
        case .conflict:
            LoreConflictSheet()
        case .shortcuts:
            LoreShortcutsSheet()
        }
    }

    private func confirm(_ title: String, _ line: String, action: CoreAction, danger: Bool) -> some View {
        CoreSheet(title, symbol: nil, subtitle: line) {
            EmptyView()
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Cancel", key: .cancel) { model.sheet = nil }, primary: action, danger: danger)
        }
    }
}

/// Both devices changed the same line: the two versions side by side; Keep Selected, Keep Both, or Decide Later.
private struct LoreConflictSheet: View {
    @Environment(LoreModel.self) private var model
    @State private var mine = true

    var body: some View {
        let conflict = model.conflict
        // From the page's text now: what was typed after the save that overlapped counts too.
        let lines = conflict?.lines(model.text) ?? (mine: "", theirs: "")
        let whole = conflict?.overlap.wholeNote == true
        let titleOnly = conflict?.overlap.title != nil && conflict?.overlap.regions.isEmpty == true
        let name = model.note(model.currentID)?.title ?? "this note"
        CoreSheet(
            whole
                ? "The whole note changed on both sides"
                : titleOnly ? "This note was renamed on both sides" : "The same line changed on both sides",
            symbol: nil,
            subtitle: whole
                ? "“\(name)” changed too much on both sides to merge line by line. Keep one version, or both one after the other."
                : titleOnly
                    ? "Everything else in “\(name)” merged on its own. Pick which title to keep."
                    : "Lore merged everything else in “\(name)” on its own. Pick which version of this line to keep.",
            width: CoreModalWidth.wide
        ) {
            HStack(alignment: .top, spacing: Space.s3) {
                side(
                    "This Mac", detail: model.lastEditAt.formatted(.dateTime.hour().minute()), text: lines.mine,
                    on: mine
                ) {
                    mine = true
                }
                // "On Core", never the device's name as a second writer beside "This Mac": the device may be this Mac.
                side(
                    "On Core",
                    detail: [conflict?.overlap.device, conflict?.overlap.at.formatted(.dateTime.hour().minute())]
                        .compactMap { $0 }.joined(separator: " · "),
                    text: lines.theirs, on: !mine
                ) { mine = false }
            }
        } footer: {
            Button("Keep Both") { model.keepBoth() }.buttonStyle(CoreButtonStyle(.secondary))
            Spacer(minLength: Space.s3)
            Button("Decide Later") { model.decideLater() }.buttonStyle(CoreButtonStyle(.secondary))
                .coreShortcut(.cancel)
            if whole {
                Button("Keep Core’s") { model.keep(mine: false) }.buttonStyle(CoreButtonStyle(.secondary))
                Button("Keep This Mac") { model.keep(mine: true) }.buttonStyle(CoreButtonStyle(.prominent))
                    .coreShortcut(.primary)
            } else {
                Button("Keep Selected") { model.keep(mine: mine) }.buttonStyle(CoreButtonStyle(.prominent))
                    .coreShortcut(.primary)
            }
        }
    }

    private func side(_ who: String, detail: String, text: String, on: Bool, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: Space.s2) {
                HStack(spacing: Space.s1h) {
                    Image(systemName: "laptopcomputer").foregroundStyle(GlassInk.tertiary)
                    Text(who).fontWeight(.semibold).foregroundStyle(GlassInk.primary)
                    Text(detail).foregroundStyle(GlassInk.tertiary)
                }
                // A whole note shows its first lines; the choice is about which note, not every line of it.
                Text(text).coreFont(size: MacTextSize.body, design: .monospaced).foregroundStyle(GlassInk.primary)
                    .lineLimit(10).fixedSize(horizontal: false, vertical: true)
            }
            .coreFont(size: MacTextSize.detail)
            .padding(Space.s3)
            .frame(maxWidth: .infinity, minHeight: Space.s8 * 3, alignment: .topLeading)
            .background(on ? GlassInk.selection : GlassInk.well, in: coreShape(Radius.cardMac))
            .contentShape(coreShape(Radius.cardMac))
        }
        .buttonStyle(CoreQuietPressStyle())
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// ⌘/ in Lore: its keys, in two columns.
struct LoreShortcutsSheet: View {
    @Environment(LoreModel.self) private var model

    /// Lore's keys, then every key the editor binds (the editor guide's E3).
    static let groups: [(String, [(String, String)])] = [
        (
            "Notes",
            [
                ("⌘N", "New note"), (LoreKey.today.keys, "Today’s note"), ("⌘K", "Go to a note or search"),
                (LoreKey.drawer.keys, "Show or hide the drawer"), ("⌘[  ⌘]", "Back · Forward"),
                ("⌘⌫", "Move to Trash"),
                (LoreKey.findAll.keys, "Search in All Notes"), (LoreKey.linked.keys, "Linked notes"),
                (LoreKey.history.keys, "History"), ("esc", "Close the top layer"),
            ]
        ),
        (
            "Writing",
            [
                ("⌘B  ⌘I", "Bold · Italic"), ("⇧⌘X", "Strikethrough"), ("⌘E", "Inline code"),
                ("⌘K", "Link (with text selected)"), ("⌘1 ⌘2 ⌘3", "Heading"), ("⇧⌘7 · ⇧⌘8", "Bulleted · Numbered list"),
                ("⇧⌘9", "To-do list"), ("⌥⌘C", "Code block"), ("⌘D", "Duplicate the block"), ("/", "Insert a block"),
                ("[[", "Link to a note"), ("⇧↩", "Line break"), ("⇥  ⇧⇥", "Indent · Outdent a list item"),
            ]
        ),
    ]

    var body: some View {
        CoreSheet("Keyboard shortcuts", symbol: nil, width: CoreModalWidth.wide) {
            HStack(alignment: .top, spacing: Space.s6) {
                ForEach(Self.groups, id: \.0) { group, rows in
                    VStack(alignment: .leading, spacing: Space.s1h) {
                        Text(group).coreFont(size: MacTextSize.meta, weight: .semibold)
                            .foregroundStyle(GlassInk.tertiary)
                        ForEach(rows, id: \.1) { keys, words in
                            HStack {
                                Text(words).foregroundStyle(GlassInk.primary)
                                Spacer(minLength: Space.s2)
                                CoreKeycap(keys)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        } footer: {
            Button("Done") { model.sheet = nil }.buttonStyle(CoreButtonStyle(.prominent)).coreShortcut(.primary)
        }
    }
}
