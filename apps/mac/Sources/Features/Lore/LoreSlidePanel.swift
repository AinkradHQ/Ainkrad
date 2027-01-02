import AinkradUI
import SwiftUI

/// The slide-over (the mockup's `.bslide`): Outline (jump to a heading), Linked (backlinks with their line, mentions with
/// Link) and History (every version, its diff in the page), behind tabs; × or Esc closes it.
struct LoreSlidePanel: View {
    let slide: LoreModel.Slide
    @Environment(LoreModel.self) private var model
    /// The links out as counted when the tab or the note last changed: the Linked tab's badge while another tab
    /// shows, so typing never parses the note for it.
    @State private var counted = 0

    var body: some View {
        let out = slide == .linked ? model.linksTo : []
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s1h) {
                CoreTabs(
                    "Panel",
                    tabs: LoreModel.Slide.allCases.map { tab in
                        CoreTab(
                            tab, tab.title,
                            count: tab == .linked
                                ? "\((slide == .linked ? out.count : counted) + (model.note(model.currentID)?.linkedCount ?? 0))"
                                : nil)
                    },
                    selection: Binding(get: { slide }, set: { model.toggle($0) }))
                Spacer(minLength: 0)
                CoreIconButton(symbol: "xmark", label: "Close (esc)") { model.closeSlide() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.half) {
                    switch slide {
                    case .outline: outline
                    case .linked: linked(out)
                    case .history: history
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
        }
        .padding(Space.s2h)
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: [slide.rawValue, model.currentID ?? ""], initial: true) { counted = model.linksTo.count }
    }

    private func label(_ text: String) -> some View {
        Text(text).coreFont(size: MacTextSize.detail, weight: .semibold).foregroundStyle(GlassInk.secondary)
            .padding(EdgeInsets(top: Space.s2h, leading: Space.s2, bottom: Space.s1, trailing: Space.s2))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Outline

    @ViewBuilder private var outline: some View {
        let headings = LoreMarkdown.headings(model.text)
        label("On this page · click to jump")
        if headings.isEmpty {
            note("No headings yet. Start a line with ## to add one.")
        }
        ForEach(Array(headings.enumerated()), id: \.offset) { i, heading in
            Button {
                // The same words may head more than one section: the page counts which one this is.
                let nth = headings[..<i].filter { $0.title == heading.title }.count
                model.toEditor(.jumpToHeading(text: heading.title, nth: nth))
            } label: {
                LoreRowLabel(symbol: nil, title: heading.title, indent: heading.level > 1 ? Space.s3 : 0)
                    .fontWeight(heading.level == 1 ? .semibold : .regular)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Linked

    @ViewBuilder private func linked(_ out: [NoteItem]) -> some View {
        if out.isEmpty && model.linked.isEmpty && model.mentions.isEmpty {
            HStack(spacing: Space.s1) {
                Text("No notes link here yet. Type")
                CoreKeycap("[[")
                Text("in any note to link one.")
            }
            .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            .padding(Space.s2)
        } else {
            if !out.isEmpty { label("Links to \(LoreWords.notes(out.count))") }
            ForEach(out) { note in
                Button {
                    model.open(note.id)
                } label: {
                    LoreRowLabel(symbol: LoreSymbol.note, title: note.title)
                }
                .buttonStyle(.plain)
            }
            if !model.linked.isEmpty {
                label("Linked from \(LoreWords.notes(model.linked.count))")
                ForEach(model.linked) { link in
                    Button {
                        model.open(link.note.id)
                    } label: {
                        hit(link.note.title, right: LoreWords.when(link.note.updatedAt), line: link)
                    }
                    .buttonStyle(CoreQuietPressStyle(hoverFill: true))
                }
            }
            if !model.mentions.isEmpty {
                label("Mentioned, not linked")
                ForEach(model.mentions) { mention in
                    hit(mention.note.title, right: nil, line: mention) {
                        Button("Link") { model.linkMention(mention) }
                            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    }
                }
            }
        }
    }

    private func hit(
        _ title: String, right: String?, line: Backlink, @ViewBuilder action: () -> some View = { EmptyView() }
    ) -> some View {
        VStack(alignment: .leading, spacing: Space.half) {
            HStack(spacing: Space.s2) {
                Text(title).coreFont(size: MacTextSize.body, weight: .medium).foregroundStyle(GlassInk.primary)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if let right {
                    Text(right).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                }
                action()
            }
            Text(LoreMarks.underlined(line.line, line.marks)).coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.s2)
        .contentShape(coreShape(Radius.control))
        .accessibilityElement(children: .combine)
    }

    // MARK: History

    @ViewBuilder private var history: some View {
        label("Versions, kept in Core")
        ForEach(Array(model.versions.enumerated()), id: \.element.id) { i, version in
            Button {
                model.pickVersion(model.historyPick == version.n ? nil : version.n)
            } label: {
                VStack(alignment: .leading, spacing: Space.half) {
                    HStack {
                        Text((i == 0 ? "Now · " : "") + LoreWords.versionTime(version.at))
                            .coreFont(size: MacTextSize.body, weight: .medium).foregroundStyle(GlassInk.primary)
                        Spacer(minLength: Space.s2)
                        Text(LoreWords.changed(version, first: i == model.versions.count - 1 && version.n == 1))
                            .coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
                    }
                    Text(version.device).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                }
                .padding(Space.s2)
                .background(model.historyPick == version.n ? GlassInk.selection : .clear, in: coreShape(Radius.control))
                .contentShape(coreShape(Radius.control))
            }
            .buttonStyle(CoreQuietPressStyle(hoverFill: model.historyPick != version.n))
            if let session = version.sessionID {
                Button("Open AI Session") { model.openSession(session) }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
            }
        }
        note("Saves made close together show as one version. Pick one to see what it changed.")
    }

    private func note(_ text: String) -> some View {
        Text(text).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            .fixedSize(horizontal: false, vertical: true).padding(Space.s2)
    }
}

/// Marked words in a line of text: a link underlined, a search match on the selection fill.
enum LoreMarks {
    /// The line without its links' `[[`, `]]` and `|alias` markers, as the page shows it, and the marks moved to match.
    static func unbracketed(_ line: String, _ marks: [Range<Int>]) -> (String, [Range<Int>]) {
        let chars = Array(line)
        var out: [Character] = []
        var map: [Int] = []  // map[i]: where character i of `line` lands in `out`
        var i = 0
        while i < chars.count {
            map.append(out.count)
            if i + 1 < chars.count, (chars[i] == "[" && chars[i + 1] == "[") || (chars[i] == "]" && chars[i + 1] == "]")
            {
                map.append(out.count)
                i += 2
                continue
            }
            out.append(chars[i])
            i += 1
        }
        map.append(out.count)
        let moved = marks.compactMap { mark -> Range<Int>? in
            guard mark.lowerBound >= 0, mark.upperBound < map.count else { return nil }
            let range = map[mark.lowerBound]..<map[mark.upperBound]
            return range.isEmpty ? nil : range
        }
        return (String(out), moved)
    }

    static func underlined(_ raw: String, _ rawMarks: [Range<Int>]) -> AttributedString {
        let (line, marks) = unbracketed(raw, rawMarks)
        return CoreCommandRow.marked(line, marks, style: .underline)
    }

}
