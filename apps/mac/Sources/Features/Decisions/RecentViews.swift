import AinkradKit
import AinkradUI
import SwiftUI

/// "Recent": everything Ainkrad decided, by day. A row opens to its route and every option.
struct RecentIsland: View {
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let days = model.recent
        CoreIsland("Recent", subtitle: "Everything Ainkrad decided", fill: false) {
            if days.isEmpty {
                if !model.stores.decisions.loaded {
                    CoreIslandNote("Loading decisions…")
                } else if !model.query.isEmpty {
                    CoreIslandNote("No decision matches “\(model.query)”.")
                } else {
                    CoreStateCard(
                        symbol: "list.bullet", title: "No decisions yet",
                        line: "Start an AI Session: the machine and the account it gets are the first two.",
                        framed: false)
                }
            } else {
                VStack(alignment: .leading, spacing: Space.s1) {
                    ForEach(days, id: \.day) { day in
                        Text(Self.title(day.day)).coreFont(size: MacTextSize.meta, weight: .semibold)
                            .foregroundStyle(GlassInk.tertiary).padding(.top, Space.s2).padding(.leading, Space.s2)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(day.decisions) { DecisionRow(decision: $0) }
                    }
                }
            }
        }
    }

    private static func title(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month())
    }
}

/// One decision: what happened, why in a sentence, who decided, and its route.
private struct DecisionRow: View {
    let decision: CoreDecision
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let open = model.opened == decision.id
        VStack(alignment: .leading, spacing: Space.s2) {
            Button {
                model.opened = open ? nil : decision.id
            } label: {
                HStack(spacing: Space.s3) {
                    IconTile(DecisionWords.symbol(of: decision.kind), hue: decision.right == false ? .amber : .accent)
                    VStack(alignment: .leading, spacing: Space.half) {
                        // What happened takes a second line in a narrow tile: tiled to a third it was cut before
                        // it said which request (2027-01-01 walk).
                        Text(DecisionWords.line(decision, subject: model.subject(of: decision)))
                            .coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.primary)
                            .lineLimit(open ? nil : 2)
                        Text(DecisionWords.why(decision)).coreFont(size: MacTextSize.detail)
                            .foregroundStyle(GlassInk.tertiary).lineLimit(open ? nil : 1)
                    }
                    Spacer(minLength: Space.s2)
                    if let check { CoreChip(check, compact: true) }
                    RouteDots(decision: decision)
                    Text(RelativeAge.short(decision.at, now: .now)).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary).monospacedDigit()
                    Image(systemName: "chevron.right").coreFont(size: MacTextSize.meta, weight: .semibold)
                        .foregroundStyle(GlassInk.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(Space.s2)
                .contentShape(coreShape(Radius.row))
            }
            .buttonStyle(CoreQuietPressStyle(hoverFill: true))
            .accessibilityHint(open ? "Hides why" : "Shows why")
            if open {
                VStack(spacing: Space.s2) {
                    RouteStages(decision: decision)
                    OptionList(decision: decision)
                    if model.canCheck(decision) { ownCheck }
                }
                .padding([.horizontal, .bottom], Space.s2)
                .transition(.opacity)
            }
        }
        .background(open ? GlassInk.well : .clear, in: coreShape(Radius.row))
    }

    /// The person's own check of a decision that acted without asking: what they would have picked. What happened
    /// stays; the answer counts for or against its type.
    private var ownCheck: some View {
        HStack(spacing: Space.s2) {
            Text("What would you have picked?").coreFont(size: MacTextSize.detail)
                .foregroundStyle(GlassInk.secondary)
            Spacer(minLength: Space.s2)
            ForEach(DecisionWords.options(of: decision), id: \.id) { option in
                Button(option.label) { model.check(decision, with: option.id) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .help("Counts as a check of \(DecisionWords.name(of: decision.kind, in: model.kinds))")
            }
        }
        .padding(.horizontal, Space.s2)
    }

    /// How the person checked it, when they did.
    private var check: String? {
        // Its AI Session ended before the person answered.
        if decision.asked != nil, decision.answer == nil { return "Not answered" }
        return switch decision.asked {
        case .blind: "Blind check"
        case .spot: "Spot check"
        case .suggest: decision.answer == decision.pick ? "You accepted" : "You changed it"
        case nil: decision.decider == "human" ? "You" : nil
        }
    }
}
