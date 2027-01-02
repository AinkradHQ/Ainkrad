import AinkradKit
import AinkradUI
import SwiftUI

/// A session's plan wherever it stands: waiting for the person's answer, approved, and the steps the agent ticks off.
struct SessionPlan {
    /// The plan that waits for an answer.
    private(set) var waiting: String?
    private(set) var waitingAsk: String?
    /// The last plan the person approved: what the work is checked against.
    private(set) var approved: String?
    private(set) var steps: [SessionTimeline.PlanEntry] = []

    init(_ timeline: SessionTimeline?) {
        guard let timeline else { return }
        steps = timeline.plan
        waiting = timeline.openAsk?.readablePlan
        waitingAsk = timeline.openAsk?.id
        approved =
            timeline.items.reversed().lazy.compactMap { item -> String? in
                guard case .ask(let ask) = item.content, let plan = ask.readablePlan,
                    let kind = ask.chosen?.kind, kind == .allowOnce || kind == .allowAlways
                else { return nil }
                return plan
            }
            .first
    }

    var isEmpty: Bool { waiting == nil && approved == nil && steps.isEmpty }
}

/// The side panel's Plan: the plan that waits, whole, at the panel's height; after approval its steps with a square
/// check each, the approved plan one click away. It said "No plan yet" beside a plan that waited in a window ten
/// lines tall (2027-01-01 walk).
struct PlanTab: View {
    let plan: SessionPlan
    /// The approved plan in place of its steps.
    @State private var whole = false
    @Environment(\.corePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if let waiting = plan.waiting, let ask = plan.waitingAsk {
                note("Waits for your approval")
                PlanText(waiting)
                PlanEnd(ask: ask)
            } else if plan.steps.isEmpty {
                if let approved = plan.approved {
                    note("You approved this plan")
                    PlanText(approved)
                } else {
                    Text("No plan yet. Start in Plan mode, or ask it to plan, and its steps show here.")
                        .coreFont(size: MacTextSize.body).foregroundStyle(GlassInk.secondary)
                }
            } else {
                HStack {
                    note("\(plan.steps.count { $0.status == .completed }) of \(plan.steps.count) done")
                    Spacer(minLength: Space.s2)
                    if plan.approved != nil {
                        Button(whole ? "Show the Steps" : "Show the Plan") { whole.toggle() }
                            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                            .help(whole ? "Back to the steps it ticks off" : "The plan you approved, whole")
                    }
                }
                if whole, let approved = plan.approved { PlanText(approved) } else { steps }
            }
        }
    }

    private func note(_ words: String) -> some View {
        Text(words).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            ForEach(Array(plan.steps.enumerated()), id: \.offset) { _, entry in
                HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                    Image(systemName: symbol(entry.status))
                        .foregroundStyle(entry.status == .completed ? palette.tone(.positive) : GlassInk.tertiary)
                    Text(entry.content)
                        .foregroundStyle(entry.status == .completed ? GlassInk.tertiary : GlassInk.primary)
                        .strikethrough(entry.status == .completed)
                        .fontWeight(entry.status == .inProgress ? .semibold : .regular)
                }
                .coreFont(size: MacTextSize.body)
            }
        }
    }

    private func symbol(_ status: SessionTimeline.PlanStatus) -> String {
        switch status {
        case .completed: "checkmark.square.fill"
        case .inProgress: "square.dotted"
        case .pending: "square"
        }
    }
}

/// Closes the side panel where it, or the plan, stands in the conversation's place.
struct BackToConversation: View {
    @Environment(SessionsModel.self) private var model

    var body: some View {
        Button {
            model.togglePanel()
        } label: {
            Label("Conversation", systemImage: "chevron.left")
        }
        .buttonStyle(CoreButtonStyle(.secondary, size: .small))
        .help("Back to the conversation")
    }
}

/// The waiting plan in place of the conversation, where the window has no room for the side panel: whole, in one
/// scroll, with the answers still under it on the message box.
struct PlanReader: View {
    let plan: String
    /// The request that waits on it.
    let ask: String
    @Environment(SessionsModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                BackToConversation()
                Text("The plan").coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                Spacer(minLength: Space.s2)
                Text("Waits for your approval").coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
            }
            ScrollView {
                PlanText(plan)
                PlanEnd(ask: ask)
            }
            .scrollIndicators(.automatic)
            // Each request's plan starts at its top, never where the one before was left.
            .id(SessionsModel.askKey(model.selection ?? "", ask))
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coreWell(radius: Radius.cardMac)
        .padding(Space.s3)
    }
}

/// After a waiting plan's last line, inside its scroll: once it is in view, the whole plan was within reach.
private struct PlanEnd: View {
    let ask: String
    @Environment(SessionsModel.self) private var model

    var body: some View {
        Color.clear
            .frame(height: 1)
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.bounds(of: .scrollView).map { $0.minY <= 0 && proxy.size.height <= $0.maxY } ?? false
            } action: { seen in
                if seen { model.sawPlanEnd(of: ask) }
            }
    }
}

/// On the card that asks to approve it, while the plan itself isn't open: how it begins, how long it is, and the way
/// to read it whole.
struct PlanExcerpt: View {
    let plan: String
    @Environment(SessionsModel.self) private var model

    /// The lines of the plan the card shows.
    static let shown = 5

    /// The card shows all of it, readable at a glance: a few short lines, no code and no table.
    static func isWhole(_ plan: String) -> Bool {
        let lines = lines(plan)
        return lines.count <= shown && plan.count <= 400
            && !lines.contains {
                let line = $0.trimmingCharacters(in: .whitespaces)
                return line.hasPrefix("```") || line.hasPrefix("|")
            }
    }

    private static func lines(_ plan: String) -> [Substring] {
        plan.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
    }

    var body: some View {
        let lines = Self.lines(plan)
        VStack(alignment: .leading, spacing: Space.s2) {
            PlanText(lines.prefix(Self.shown).joined(separator: "\n"))
            HStack(spacing: Space.s2) {
                Text(
                    Self.isWhole(plan)
                        ? "The whole plan"
                        : lines.count > Self.shown
                            ? "The first \(Self.shown) of \(lines.count) lines" : "Read it to its end to approve"
                )
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                Spacer(minLength: Space.s2)
                Button("Read the Plan") { model.open(.plan) }
                    .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                    .help("Read the whole plan at full height")
            }
        }
        .padding(Space.s3)
        .coreWell(radius: Radius.control)
    }
}

/// A plan's words as the agent wrote them. Its code wraps: a line scrolled out sideways was approved unread.
private struct PlanText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            ForEach(Array(PlanPiece.split(text).enumerated()), id: \.offset) { _, piece in
                if piece.isCode {
                    Text(piece.text).coreFont(size: MacTextSize.detail, design: .monospaced).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Space.s3)
                        .coreWell(radius: Radius.control)
                } else {
                    CoreMarkdown(piece.text).coreFont(size: MacTextSize.body)
                }
            }
        }
        .foregroundStyle(GlassInk.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A plan cut at its code fences, read as `MarkdownBlock` reads them.
struct PlanPiece: Equatable {
    let text: String
    let isCode: Bool

    static func split(_ plan: String) -> [PlanPiece] {
        var pieces: [PlanPiece] = []
        var lines: [String] = []
        var inCode = false
        func close() {
            if !lines.isEmpty { pieces.append(PlanPiece(text: lines.joined(separator: "\n"), isCode: inCode)) }
            lines = []
        }
        for line in plan.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                close()
                inCode.toggle()
            } else {
                lines.append(line)
            }
        }
        close()
        return pieces
    }
}
