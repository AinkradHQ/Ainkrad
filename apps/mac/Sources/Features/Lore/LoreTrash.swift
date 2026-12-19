import AinkradUI
import SwiftUI

/// Trash (the mockup's `.ltrash`): a page-sized island with its notes, each with Restore and Delete Forever… on hover or
/// selection, and Empty Trash…. Nothing is deleted on its own; both deletes confirm.
struct LoreTrash: View {
    let width: LoreWidth
    @Environment(LoreModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                if !model.drawerPinned || width == .narrow { LoreDrawerButton() }
                VStack(alignment: .leading, spacing: Space.half) {
                    Text("Trash").coreFont(size: MacTextSize.large, weight: .semibold).accessibilityAddTraits(.isHeader)
                    Text(
                        model.trash.isEmpty
                            ? "Empty" : "\(LoreWords.notes(model.trash.count)) · kept until you empty Trash"
                    )
                    .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                }
                Spacer(minLength: Space.s2)
                if !model.trash.isEmpty {
                    Button("Empty Trash…") { model.sheet = .emptyTrash }
                        .buttonStyle(CoreButtonStyle(.quietDanger, size: .medium))
                }
            }
            .padding(.horizontal, Space.s2)
            if model.trash.isEmpty {
                CoreStateCard(
                    symbol: LoreSymbol.trash, title: "Trash is empty",
                    line: "Notes you move to Trash wait here until you empty it. Nothing is deleted on its own.",
                    framed: false
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: Space.half) {
                        ForEach(model.trash) { note in LoreTrashRow(note: note) }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coreIsland()
    }
}

private struct LoreTrashRow: View {
    let note: NoteItem
    @Environment(LoreModel.self) private var model
    @State private var hover = false

    var body: some View {
        let on = model.trashSelection == note.id
        HStack(spacing: Space.s3) {
            IconTile(LoreSymbol.note, hue: .faint, size: MacSize.controlLg)
            VStack(alignment: .leading, spacing: Space.half) {
                Text(note.title).coreFont(size: MacTextSize.body, weight: .semibold).lineLimit(1)
                Text(line).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary).lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            HStack(spacing: Space.s1) {
                Button("Restore", systemImage: "arrow.counterclockwise") { model.restore(note.id) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                Button("Delete Forever…") { model.sheet = .deleteForever(note.id) }
                    .buttonStyle(CoreButtonStyle(.quietDanger, size: .small))
            }
            .opacity(on || hover ? 1 : 0)
            .allowsHitTesting(on || hover)
        }
        .padding(.horizontal, Space.s2)
        .frame(minHeight: MacSize.controlLg + Space.s5)
        .background(on ? GlassInk.selection : hover ? GlassInk.well : .clear, in: coreShape(Radius.control))
        .contentShape(coreShape(Radius.control))
        .onTapGesture { model.trashSelection = note.id }
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(note.title), \(line)")
    }

    private var line: String {
        let from = model.folder(note.folderID)?.name ?? "Notes"
        let when = note.deletedAt.map { RelativeAge.ago($0, now: .now) } ?? "a while ago"
        return "From \(from) · deleted \(when)"
    }
}
