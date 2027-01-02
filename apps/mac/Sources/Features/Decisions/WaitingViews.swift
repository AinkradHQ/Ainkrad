import AinkradKit
import AinkradUI
import SwiftUI

/// "Waiting for you": the decision in view in full, the others as one line each.
struct WaitingIsland: View {
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let waiting = model.waiting
        CoreIsland("Waiting for you", count: model.waitingCount == 0 ? nil : model.waitingCount, fill: false) {
            if !waiting.isEmpty {
                KeyHints(opens: model.current.flatMap(DecisionWords.sessionToAnswerIn) != nil)
            }
        } content: {
            if waiting.isEmpty {
                // A session's own request is answered in its session: "nothing waits" here read as nothing at all.
                let sessions = model.needing.sessions
                CoreStateCard(
                    symbol: "checkmark", title: sessions == 0 ? "Nothing waits for you" : "No decision waits",
                    line: sessions == 0
                        ? "Suggestions and blind checks show here when Ainkrad needs your answer."
                        : "\(AwayWords.waits((sessions, 0)) ?? ""): the bell lists what they ask.",
                    framed: false)
            } else {
                VStack(spacing: Space.s2) {
                    ForEach(waiting) { decision in
                        if decision.id == model.current?.id {
                            WaitingCard(decision: decision)
                        } else {
                            WaitingLine(decision: decision)
                        }
                    }
                }
            }
        }
    }
}

/// The keys that answer a waiting decision.
private struct KeyHints: View {
    /// The one in view is answered in its session: Return opens it, and no key answers.
    let opens: Bool

    var body: some View {
        HStack(spacing: Space.s2) {
            hint("↑ ↓", "move")
            hint("⏎", opens ? "open" : "accept")
            if !opens { hint("1 2", "choose") }
        }
        .accessibilityHidden(true)
    }

    private func hint(_ keys: String, _ word: String) -> some View {
        HStack(spacing: Space.s1) {
            CoreKeycap(keys)
            Text(word).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
        }
    }
}

/// A waiting decision that isn't in view: its question and how it is asked.
private struct WaitingLine: View {
    let decision: CoreDecision
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        Button {
            model.selection = decision.id
        } label: {
            HStack(spacing: Space.s3) {
                IconTile(DecisionWords.symbol(of: decision.kind), hue: .accent)
                VStack(alignment: .leading, spacing: Space.half) {
                    Text(DecisionWords.question(decision, subject: model.subject(of: decision)))
                        .coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                    Text(model.context(of: decision)).coreFont(size: MacTextSize.detail)
                        .foregroundStyle(GlassInk.tertiary)
                }
                .lineLimit(1)
                Spacer(minLength: Space.s2)
                AskChip(decision: decision)
            }
            .padding(Space.s3)
            .contentShape(coreShape(Radius.cardMac))
        }
        .buttonStyle(CoreQuietPressStyle(hoverFill: true))
        .coreWell()
    }
}

/// How a decision is asked: its pick when that is shown, else that it is a blind or spot check.
private struct AskChip: View {
    let decision: CoreDecision

    var body: some View {
        switch decision.asked {
        case .blind:
            CoreChip("Blind check", symbol: "eye.slash", compact: true)
                .help("Ainkrad’s pick stays hidden until you answer, so your answer is your own")
        case .spot:
            CoreChip("Spot check", symbol: "eye.slash", compact: true)
                .help("Ainkrad already acted. Your answer checks whether it was right")
        case .suggest, nil:
            if let pick = DecisionWords.label(decision.pick, in: decision) {
                CoreChip("Ainkrad’s pick: \(pick)", compact: true)
            }
        }
    }
}

/// The waiting decision in view: its question, the options, and why Ainkrad picked what it did. A blind answer
/// just given shows whether Ainkrad picked the same.
private struct WaitingCard: View {
    let decision: CoreDecision
    @Environment(DecisionsModel.self) private var model
    @Environment(ShellModel.self) private var shell

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                IconTile(DecisionWords.symbol(of: decision.kind), hue: .accent, size: MacSize.controlMd)
                Text(DecisionWords.name(of: decision.kind, in: model.kinds))
                    .coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                if decision.asked != .suggest { AskChip(decision: decision) }
                Spacer(minLength: Space.s2)
                Text(model.context(of: decision)).coreFont(size: MacTextSize.detail)
                    .foregroundStyle(GlassInk.tertiary).lineLimit(1)
            }
            if decision.open { question } else { reveal }
        }
        .padding(Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coreWell(active: true)
    }

    @ViewBuilder private var question: some View {
        let shown = decision.asked == .suggest
        Text(DecisionWords.question(decision, subject: model.subject(of: decision)))
            .coreFont(size: MacTextSize.title, weight: .semibold).foregroundStyle(GlassInk.primary)
            .fixedSize(horizontal: false, vertical: true)
        if let detail = model.suggestion(of: decision).flatMap(DecisionWords.detail) {
            Text(detail).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let session = DecisionWords.sessionToAnswerIn(decision) {
            Button("Open AI Session") { shell.perform(.openSession(id: session)) }
                .buttonStyle(CoreButtonStyle(.prominent))
                .environment(\.coreKeycap, "⏎")
                .help("Read the whole request there, and answer it")
        } else {
            let options = DecisionWords.options(of: decision)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s2) { buttons(options, shown: shown) }
                VStack(spacing: Space.s2) { buttons(options, shown: shown) }
            }
        }
        let out = decision.candidates.filter { $0.rejected != nil }
        if !out.isEmpty {
            Text("Ruled out: " + out.map { "\($0.label) (\($0.rejected ?? ""))" }.joined(separator: ", "))
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if shown {
            WhyLine(decision: decision)
        } else {
            Text(DecisionWords.unshown(decision))
                .coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
        }
    }

    private func buttons(_ options: [Components.Schemas.DecisionCandidate], shown: Bool) -> some View {
        ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
            let pick = shown && option.id == decision.pick
            OptionButton(
                title: option.label, note: model.note(option, of: decision), pick: pick,
                keys: pick ? "⏎" : "\(index + 1)"
            ) { model.choose(index + 1) }
        }
    }

    @ViewBuilder private var reveal: some View {
        let same = decision.right == true
        CoreNotice(
            symbol: same ? "checkmark" : "exclamationmark.triangle", title: DecisionWords.reveal(decision),
            text: "Counted as a checked decision for \(DecisionWords.name(of: decision.kind, in: model.kinds)).",
            tone: same ? .positive : .caution
        ) {
            Button("Done") { model.dismiss() }.buttonStyle(CoreButtonStyle(.prominent, size: .small))
                .environment(\.coreKeycap, "⏎")
        }
        RouteStages(decision: decision)
    }
}

/// One option of a waiting decision: its name, its own line, and the key that picks it (none where keys are typed
/// into a message).
struct OptionButton: View {
    let title: String
    let note: String
    let pick: Bool
    var keys: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s2) {
                VStack(alignment: .leading, spacing: Space.half) {
                    // Never cut: when the options don't fit side by side, they stack.
                    Text(title).coreFont(size: MacTextSize.body, weight: .semibold).foregroundStyle(GlassInk.primary)
                        .fixedSize()
                    if !note.isEmpty {
                        Text(note).coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.tertiary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: Space.s2)
                if pick { CoreChip("Ainkrad’s pick", compact: true) }
                if let keys { CoreKeycap(keys) }
            }
            .padding(.horizontal, Space.s3).padding(.vertical, Space.s2)
            .frame(maxWidth: .infinity, minHeight: MacSize.controlLg + Space.s3)
            .background(pick ? GlassInk.selection : GlassInk.well, in: coreShape(Radius.control))
            .contentShape(coreShape(Radius.control))
        }
        .buttonStyle(CoreQuietPressStyle(hoverFill: true))
        .accessibilityLabel(pick ? "\(title), Ainkrad’s pick" : title)
    }
}
