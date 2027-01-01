import AinkradKit
import AinkradUI
import SwiftUI

/// Where memories apply: Everywhere, then each project, with how many each holds.
struct PlacesIsland: View {
    @Environment(BrainModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            row(nil, title: BrainWords.everywhere, subtitle: "In every project", symbol: "globe")
            if !model.projects.isEmpty {
                Text("Projects").coreFont(size: MacTextSize.meta, weight: .semibold).foregroundStyle(GlassInk.tertiary)
                    .padding(.top, Space.s2).padding(.leading, Space.s2).accessibilityAddTraits(.isHeader)
                ForEach(model.projects) { row($0.id, title: $0.name, subtitle: nil, symbol: "folder") }
            }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .coreIsland()
    }

    private func row(_ project: String?, title: String, subtitle: String?, symbol: String) -> some View {
        CoreRow(title, subtitle: subtitle, symbol: symbol, selected: model.place == project && !model.isSearching) {
            model.show(project)
        } trailing: {
            CountBadge(model.memories(in: project).count, tone: .neutral, label: "memories")
        }
    }
}

/// The places as tabs, for a narrow window.
struct PlaceTabs: View {
    @Environment(BrainModel.self) private var model

    var body: some View {
        let tabs =
            [tab(nil, BrainWords.everywhere)] + model.projects.map { tab($0.id, $0.name) }
        ScrollView(.horizontal) {
            CoreTabs("Places", tabs: tabs, selection: Binding(get: { model.place }, set: { model.show($0) }))
        }
        .scrollIndicators(.never)
    }

    private func tab(_ project: String?, _ title: String) -> CoreTab<String?> {
        let count = model.memories(in: project).count
        return CoreTab(project, title, count: count == 0 ? nil : "\(count)")
    }
}

/// "This week": the Brain's measure. How often you had to say something again that an earlier session was told.
struct WeekIsland: View {
    @Environment(BrainModel.self) private var model

    var body: some View {
        let weeks = model.weeks
        CoreIsland("Said again", subtitle: "The Brain’s measure", fill: false) {
            if let latest = weeks.last {
                VStack(alignment: .leading, spacing: Space.s3) {
                    VStack(alignment: .leading, spacing: Space.half) {
                        Text("\(latest.repeated)").coreFont(size: MacTextSize.greeting, weight: .semibold)
                            .foregroundStyle(GlassInk.primary).monospacedDigit()
                        Text(Self.words(latest, before: weeks.dropLast().last))
                            .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if weeks.count > 1 { WeekBars(weeks: weeks) }
                    HStack {
                        Text("Prompts you typed that week").foregroundStyle(GlassInk.secondary)
                        Spacer(minLength: Space.s2)
                        Text("\(latest.typed)").foregroundStyle(GlassInk.primary).monospacedDigit()
                    }
                    .coreFont(size: MacTextSize.detail)
                }
            } else {
                CoreIslandNote(
                    model.status == nil
                        ? "Loading…"
                        : "Counted from your AI Sessions: how often a prompt says again what an earlier one did.")
            }
        }
    }

    /// "times you said something again, in the week of 28 Dec. 9 the week before."
    static func words(_ week: BrainWeek, before: BrainWeek?) -> String {
        let times = week.repeated == 1 ? "time" : "times"
        let line = "\(times) you said something again, in the week of \(day(week.id))."
        return before.map { "\(line) \($0.repeated) the week before." } ?? line
    }

    /// "28 Dec" from Core's "2026-12-28".
    static func day(_ week: String) -> String {
        (try? Date(week, strategy: .iso8601.year().month().day())).map(BrainWords.day) ?? week
    }
}

/// One flat bar per week, oldest first, the newest in full ink. They never move.
private struct WeekBars: View {
    let weeks: [BrainWeek]

    var body: some View {
        let most = max(weeks.map(\.repeated).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: Space.s1h) {
            ForEach(weeks) { week in
                VStack(spacing: Space.s1) {
                    coreShape(Radius.chip)
                        .fill(week == weeks.last ? GlassInk.primary : GlassInk.track)
                        .frame(height: max(BrainLayout.bars * CGFloat(week.repeated) / CGFloat(most), Space.half))
                        .frame(height: BrainLayout.bars, alignment: .bottom)
                    Text("\(week.repeated)").coreFont(size: MacTextSize.meta, weight: .semibold)
                        .foregroundStyle(week == weeks.last ? GlassInk.primary : GlassInk.tertiary).monospacedDigit()
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Week of \(WeekIsland.day(week.id)): said again \(week.repeated) times")
            }
        }
    }
}
