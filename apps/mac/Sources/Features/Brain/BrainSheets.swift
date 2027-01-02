import AinkradKit
import AinkradUI
import SwiftUI

/// "Add a Memory": the sentence, its kind, where it applies and the reason.
struct AddMemorySheet: View {
    @State var draft: MemoryDraft
    @Environment(BrainModel.self) private var model

    var body: some View {
        let ready = !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        CoreSheet(
            "Add a Memory", symbol: "plus",
            subtitle:
                "One sentence, as you would tell a colleague. New AI Sessions are told it before your first prompt, running ones with your next."
        ) {
            VStack(alignment: .leading, spacing: Space.s3) {
                if let source = draft.source {
                    CoreNotice(
                        symbol: "text.bubble", title: "From “\(source.sessionTitle)”",
                        text: "Reword it so it reads on its own. The memory keeps this session as its source."
                    ) { EmptyView() }
                }
                CoreTextArea("Memory", placeholder: "Use merge commits; never squash.", text: $draft.body)
                HStack(alignment: .top, spacing: Space.s3) {
                    CoreSelect("Kind", selection: $draft.kind, options: BrainWords.kinds)
                    CoreSelect("Applies to", selection: $draft.project, options: model.places)
                }
                CoreTextField("Why", placeholder: "Optional. Sessions are told it with the memory.", text: $draft.why)
            }
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Cancel", key: .cancel) { model.adding = nil },
                primary: CoreAction("Save", key: .command, enabled: ready) { model.confirm(draft) })
        }
    }
}

/// "What Sessions Are Told": the page an AI Session in the place gets before the first prompt, word for word.
struct ToldSheet: View {
    let page: ToldPage
    @Environment(BrainModel.self) private var model

    var body: some View {
        let brief = page.brief
        CoreSheet(
            "What Sessions Are Told", symbol: "eye",
            subtitle:
                "An AI Session in \(page.place) gets this before your first prompt. It is not part of the session’s history.",
            width: CoreModalWidth.wide
        ) {
            VStack(alignment: .leading, spacing: Space.s3) {
                part("Your notes", brief.text)
                VStack(alignment: .leading, spacing: Space.s1) {
                    CoreMeter(
                        Double(brief.words) / Double(max(brief.page, 1)), label: "Words used of the page")
                    Text(size).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                }
                // What Ainkrad itself tells every agent: the sheet's name was only half true without it.
                if let rules = brief.rules, !rules.isEmpty {
                    part("Ainkrad’s own rules", rules)
                    Text("Every AI Session is told these too, worded for its repos. They can’t be changed here.")
                        .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Copy") {
                    CoreClipboard.copy([brief.text, brief.rules].compactMap(\.self).joined(separator: "\n\n"))
                },
                primary: CoreAction("Done", key: .primary) { model.told = nil })
        }
    }

    /// One part of what a session is told, under its name: the words as the agent reads them.
    private func part(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s1h) {
            Text(title).coreFont(size: MacTextSize.detail, weight: .semibold).foregroundStyle(GlassInk.secondary)
            ScrollView {
                Text(text).coreFont(size: MacTextSize.detail, design: .monospaced)
                    .foregroundStyle(GlassInk.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(Space.s3)
            }
            // As tall as its text, up to a page: two boxes each took half the sheet, with a band under short rules.
            .frame(maxHeight: BrainLayout.page).fixedSize(horizontal: false, vertical: true)
            .background(GlassInk.well, in: coreShape(Radius.cardMac))
        }
    }

    /// "212 of 600 words · 12 memories", and what didn't fit.
    private var size: String {
        let brief = page.brief
        let fit =
            "\(brief.words) of \(brief.page) words · \(brief.memories == 1 ? "1 memory" : "\(brief.memories) memories")"
        return brief.leftOut == 0 ? fit : "\(fit) · \(brief.leftOut) left out: the page is full"
    }
}
