import AinkradUI
import SwiftUI

/// The `[[` picker and the missing-link popover, drawn at the caret over the editor (the mockup's `.lpick` and
/// `.mpop`): the house's glass panel, rows on the selection fill, keycaps from AinkradUI. They pop in (Reduce Motion:
/// a fade).
struct EditorPopovers: View {
    let controller: LoreEditorController
    let links: LoreEditorLinks
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if let picker = controller.picker {
                    LinkPicker(picker: picker, controller: controller)
                        .offset(
                            place(
                                picker.anchor, width: Size.picker, height: Size.pickerHeight(picker.rows.count),
                                in: proxy.size, dx: -Space.s1)
                        )
                        .transition(pop)
                }
                if let missing = controller.missing {
                    MissingLinkPopover(missing: missing, folder: links.folder, controller: controller)
                        .offset(
                            place(
                                missing.anchor, width: Size.missing, height: Size.missingHeight, in: proxy.size, dx: 0)
                        )
                        .transition(pop)
                }
            }
            .animation(Motion.calm(Motion.out(Size.pop), reduce), value: controller.picker == nil)
            .animation(Motion.calm(Motion.out(Size.pop), reduce), value: controller.missing)
        }
    }

    private var pop: AnyTransition {
        reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading))
    }

    /// Below the anchor, or above it when the editor has no room below; kept inside the editor's width.
    private func place(_ anchor: CGRect, width: CGFloat, height: CGFloat, in size: CGSize, dx: CGFloat) -> CGSize {
        let x = max(Space.s2, min(anchor.minX + dx, size.width - width - Space.s2))
        let below = anchor.maxY + Space.s2
        let fits = below + height <= size.height - Space.s2
        return CGSize(width: x, height: fits ? below : max(Space.s2, anchor.minY - Space.s2 - height))
    }

    enum Size {
        static let picker: CGFloat = 340
        static let missing: CGFloat = 320
        static let pop: Double = 0.14
        /// Heights before drawing, to pick below or above: a header, rows, Create and the hints.
        static func pickerHeight(_ rows: Int) -> CGFloat { CGFloat(rows + 1) * 34 + 72 }
        static let missingHeight: CGFloat = 128
    }
}

/// "Link to a note": the matches with their letters bold and their folder, then "Create “…”".
private struct LinkPicker: View {
    let picker: LoreEditorController.Picker
    let controller: LoreEditorController

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Link to a note").coreFont(size: MacTextSize.meta, weight: .semibold).foregroundStyle(
                GlassInk.tertiary
            )
            .padding(.horizontal, Space.s2).padding(.top, Space.s2).padding(.bottom, Space.half)
            ForEach(Array(picker.rows.enumerated()), id: \.element.id) { index, row in
                Button {
                    controller.pick(row)
                } label: {
                    rowLabel(symbol: "doc", lit: index == picker.selected) {
                        highlighted(row)
                    } trailing: {
                        Text(row.candidate.folder ?? "").foregroundStyle(GlassInk.tertiary)
                    }
                }
                .buttonStyle(.plain)
            }
            if !picker.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Button {
                    controller.pickCreate()
                } label: {
                    rowLabel(symbol: "plus", lit: picker.createSelected) {
                        Text("Create “\(picker.query.trimmingCharacters(in: .whitespaces))”").fontWeight(.medium)
                    } trailing: {
                        CoreKeycap("⌘↩")
                    }
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: Space.s4) {
                hint("↩", "link")
                hint("esc", "keep typing")
            }
            .padding(.horizontal, Space.s2).padding(.top, Space.s2h).padding(.bottom, Space.s1)
        }
        .padding(Space.s1h)
        .frame(width: EditorPopovers.Size.picker, alignment: .leading)
        .coreFrame(radius: Radius.cardMac + Space.s1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Link to a note")
    }

    private func rowLabel<Title: View, Trailing: View>(
        symbol: String, lit: Bool, @ViewBuilder title: () -> Title, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: Space.s2h) {
            Image(systemName: symbol).foregroundStyle(GlassInk.secondary).frame(width: Space.s4)
            title().lineLimit(1)
            Spacer(minLength: Space.s2)
            trailing().coreFont(size: MacTextSize.detail)
        }
        .coreFont(size: MacTextSize.body)
        .padding(.horizontal, Space.s2).padding(.vertical, Space.s1h + 1)
        .background(lit ? GlassInk.selection : .clear, in: coreShape(Radius.chip))
        .contentShape(Rectangle())
    }

    /// The title with its matched letters bold and full ink; the rest secondary.
    private func highlighted(_ row: LoreEditorController.PickerRow) -> Text {
        let matched = Set(row.matched)
        var out = AttributedString()
        for (i, ch) in row.text.enumerated() {
            var piece = AttributedString(String(ch))
            if matched.contains(i) {
                piece.font = .system(size: MacTextSize.body, weight: .bold)
                piece.foregroundColor = GlassInk.primary
            } else {
                piece.foregroundColor = GlassInk.secondary
            }
            out += piece
        }
        return Text(out)
    }

    private func hint(_ key: String, _ words: String) -> some View {
        HStack(spacing: Space.half + 1) {
            CoreKeycap(key)
            Text(words)
        }
        .coreFont(size: MacTextSize.meta)
        .foregroundStyle(GlassInk.tertiary)
    }
}

/// "“…” isn't a note yet", one line, Create Note and Cancel.
private struct MissingLinkPopover: View {
    let missing: LoreEditorController.Missing
    let folder: String?
    let controller: LoreEditorController

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1h) {
            Text("“\(missing.title)” isn’t a note yet").coreFont(size: MacTextSize.body, weight: .semibold)
            Text(line).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s1h) {
                Button("Create Note") { controller.createMissing() }
                    .buttonStyle(CoreButtonStyle(.prominent, size: .small))
                Button("Cancel") { controller.closeMissing() }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
            .padding(.top, Space.s1)
        }
        .padding(Space.s3)
        .frame(width: EditorPopovers.Size.missing, alignment: .leading)
        .coreFrame(radius: Radius.cardMac + Space.s1)
        .accessibilityElement(children: .contain)
    }

    private var line: String {
        let place = folder.map { "Create it in \($0), beside this note." } ?? "Create it beside this note."
        return place + " The link turns solid once it exists."
    }
}
