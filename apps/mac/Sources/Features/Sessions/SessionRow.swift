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

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                coreShape(2).fill(palette.tone(session.state.tone)).frame(width: 8, height: 8)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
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
            .padding(.vertical, Space.s2 - 1)
            .background { CoreSelectionFill(selected: selected, hover: hover, id: "sessions.selection", glide: glide) }
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(Motion.out(Motion.hover), value: hover)
        .help(session.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.title), \(session.state.label)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var detail: some View {
        if inNeedsYou {
            // The project in the caution tone, then what it asks: the reason to open it, before opening it.
            (Text(projectName ?? "Other project").foregroundStyle(palette.tone(.caution)).fontWeight(.medium)
                + Text(" · " + (session.askSummary ?? "Asks you something")).foregroundStyle(GlassInk.secondary))
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text("\(lastAction ?? session.state.label) · \(Self.ago(session.updatedAt, now: context.date))")
                    .foregroundStyle(GlassInk.secondary)
            }
        }
    }

    /// "now", "4 min", "3 h", "Yesterday", "3 days", then the date: short, because the row is narrow.
    nonisolated static func ago(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60)) min"
        case ..<(3600 * 12): return "\(Int(seconds / 3600)) h"
        default:
            let days =
                calendar.dateComponents(
                    [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
                ).day ?? 0
            switch days {
            case 0: return "\(Int(seconds / 3600)) h"
            case 1: return "Yesterday"
            case 2..<7: return "\(days) days"
            default: return date.formatted(.dateTime.day().month(.abbreviated))
            }
        }
    }
}
