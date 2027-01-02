import AinkradKit
import AinkradUI
import SwiftUI

/// One session in the list: its state square, the title, and a quiet line under it. In "Needs you" the line says what
/// it asks and names the project in the caution tone; elsewhere it gives the state and how long ago it changed.
struct SessionRow: View {
    let session: Session
    let inNeedsYou: Bool
    let projectName: String?
    let selected: Bool
    /// The last thing it did, when its conversation is loaded: "Ran the tests".
    var lastAction: String?
    /// The size of its edits, when known.
    var edits: (added: Int, removed: Int)?
    let glide: Namespace.ID
    let action: () -> Void
    @State private var hover = false
    @Environment(\.corePalette) private var palette
    @Environment(SessionsModel.self) private var model
    /// Settings → AI Sessions → Show tokens and cost.
    @AppStorage(Prefs.showUsage) private var showUsage: Bool

    /// How far below the title's baseline the square's bottom sits, so it reads centred on the title.
    private nonisolated static let dotDrop: CGFloat = 1
    /// The space between the title and the line under it.
    private static let lineGap: CGFloat = 2
    /// A row's top and bottom padding: a point under the grid, so a row with two lines stays compact.
    private static let verticalPadding = Space.s2 - 1

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                StatusDot(color: palette.tone(session.phase.tone))
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - Self.dotDrop }
                VStack(alignment: .leading, spacing: Self.lineGap) {
                    Text(session.title).coreFont(size: MacTextSize.body, weight: .semibold)
                        .foregroundStyle(GlassInk.primary)
                    detail.coreFont(size: MacTextSize.detail)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if let edits, edits.added + edits.removed > 0 {
                    CoreDiffCounts(added: edits.added, removed: edits.removed)
                }
            }
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Self.verticalPadding)
            .background { CoreSelectionFill(selected: selected, hover: hover, id: "sessions.selection", glide: glide) }
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .help(session.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.title), \(session.phaseLabel)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// Why it is under "Needs you" when it neither asks nor broke: its start waits for a decision.
    private var waits: String {
        model.stores.held(session.id) ? "Waits for your decision before it starts" : "Asks you something"
    }

    @ViewBuilder private var detail: some View {
        // One task started on several agents gives rows with one title until each agent names its own: the agent
        // leads the line then, as the only thing that tells them apart (2027-01-01 walk).
        let agent = model.sharesTitle(session) ? "\(model.agentName(session)) · " : ""
        if inNeedsYou {
            // The project in the caution tone, then what it asks: the reason to open it, before opening it.
            (Text(projectName ?? "Other project").foregroundStyle(palette.tone(.caution)).fontWeight(.medium)
                + Text(" · \(agent)" + (session.needLine ?? model.guardNote(session) ?? waits))
                .foregroundStyle(GlassInk.secondary))
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let usage =
                    showUsage ? session.usageLine(cost: !model.stores.onPlan(session)).map { " · \($0)" } ?? "" : ""
                let age = Self.ago(session.updatedAt, now: context.date)
                Text("\(agent)\(lastAction ?? session.phaseLabel) · \(age)\(usage)").foregroundStyle(GlassInk.secondary)
            }
        }
    }

    /// "now", "4 min", "3 h", "Yesterday", "3 days", then the date: short, because the row is narrow.
    nonisolated static func ago(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        RelativeAge.short(date, now: now, calendar: calendar)
    }
}
