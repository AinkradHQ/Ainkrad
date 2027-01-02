import AinkradKit
import AinkradUI
import SwiftUI

/// One search, two lists: the memories that match, then what was said in past AI Sessions.
struct ResultsIsland: View {
    @Environment(BrainModel.self) private var model
    /// The hits that are a tool's output or a file, shown on request: they are noise next to what was said.
    @State private var showsOutput = false

    var body: some View {
        let found = model.found
        CoreIsland("Results for “\(model.query)”", fill: false) {
            Button("Clear") { model.query = "" }
                .buttonStyle(CoreButtonStyle(.plain, size: .small)).environment(\.coreKeycap, "esc")
        } content: {
            VStack(alignment: .leading, spacing: Space.s3) {
                if model.status?.model == nil, model.status != nil {
                    CoreNotice(
                        symbol: "arrow.down.circle", title: "Past sessions are searched by their words for now",
                        text: "Search by meaning starts once Core has its local model."
                    ) { EmptyView() }
                }
                section("Memories", count: found.count) {
                    if found.isEmpty {
                        CoreIslandNote("No memory says that.")
                    } else {
                        ForEach(found) { MemoryRow(memory: $0) }
                    }
                }
                section("From past sessions", count: model.hits.count) {
                    if model.searching, model.hits.isEmpty {
                        CoreSearching("Searching past sessions…")
                    } else if model.hits.isEmpty {
                        CoreIslandNote("Nothing said in an AI Session matches.")
                    } else {
                        let (said, output) = RecordHit.split(model.hits)
                        ForEach(Array(said.enumerated()), id: \.offset) { _, hit in HitRow(hit: hit) }
                        if !output.isEmpty, !said.isEmpty {
                            Button {
                                showsOutput.toggle()
                            } label: {
                                Label(
                                    "Also in command output and files · \(output.count)",
                                    systemImage: showsOutput ? "chevron.down" : "chevron.right")
                            }
                            .buttonStyle(CoreButtonStyle(.plain, size: .small))
                            .help(showsOutput ? "Hide them" : "Show the lines a tool printed or a file held")
                        }
                        // With nothing said that matches, they are the only answer there is.
                        if showsOutput || said.isEmpty {
                            ForEach(Array(output.enumerated()), id: \.offset) { _, hit in HitRow(hit: hit) }
                        }
                    }
                }
            }
        }
    }

    private func section(_ title: String, count: Int, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.half) {
            HStack(spacing: Space.s2) {
                Text(title).coreFont(size: MacTextSize.meta, weight: .semibold).foregroundStyle(GlassInk.tertiary)
                    .accessibilityAddTraits(.isHeader)
                CountBadge(count, tone: .neutral)
            }
            .padding(.leading, Space.s2).padding(.bottom, Space.s1)
            rows()
        }
    }
}

/// A line of a past session: what was said, who said it and where. Your own typed words can become a memory.
private struct HitRow: View {
    let hit: RecordHit
    @Environment(BrainModel.self) private var model

    var body: some View {
        let saved = model.saved(hit)
        HStack(alignment: .top, spacing: Space.s3) {
            IconTile(hit.origin == .typed ? "person" : "text.bubble", hue: .slate)
            VStack(alignment: .leading, spacing: Space.half) {
                Text(CoreCommandRow.marked(hit.snippet, NoteHitRecord.characters(hit.snippet, hit.ranges)))
                    .coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.primary).lineLimit(3)
                Text(line).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary).lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            if saved {
                CoreChip("Saved", symbol: "checkmark", compact: true)
            } else if hit.origin == .typed {
                Button("Save as Memory…") { model.pick(hit) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .help("Make it a memory. You can reword it first.")
            }
            Button("Open Session") { model.openSession(hit.sessionId, Int(hit.seq)) }
                .buttonStyle(CoreButtonStyle(.plain, size: .small))
                .help("Open “\(hit.sessionTitle)” at this line")
        }
        .padding(Space.s2)
    }

    /// "Typed by you · Fix the login redirect · Harbor app · 12 Dec".
    private var line: String {
        [
            BrainWords.origin(hit.origin), hit.sessionTitle, model.stores.projects[hit.projectId]?.name,
            BrainWords.day(hit.at),
        ]
        .compactMap(\.self).joined(separator: " · ")
    }
}

extension RecordHit {
    /// What a person or an agent said, then what a tool printed, a file held or the web returned, each in the order
    /// Core ranked them.
    static func split(_ hits: [RecordHit]) -> (said: [RecordHit], output: [RecordHit]) {
        let said: Set<RecordHit.OriginPayload> = [.typed, .pasted, .agent]
        return (hits.filter { said.contains($0.origin) }, hits.filter { !said.contains($0.origin) })
    }
}
