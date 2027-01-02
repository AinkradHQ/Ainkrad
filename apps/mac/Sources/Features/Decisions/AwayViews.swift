import AinkradKit
import AinkradUI
import CoreGraphics
import SwiftUI

/// "I'm Away", or "I'm Back" while away: only then is a session's request answered for the person.
struct AwayButton: View {
    var prominent = false
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let away = model.autonomy?.away == true
        Button {
            model.toggleAway()
        } label: {
            Label(
                away ? "I’m Back" : "I’m Away",
                systemImage: away ? "figure.walk.arrival" : "figure.walk.departure")
        }
        .buttonStyle(CoreButtonStyle(prominent ? .prominent : .secondary, size: prominent ? .small : .large))
        .environment(\.coreKeycap, ShellShortcut.away.keys)
        .disabled(model.autonomy == nil)
        .help(
            away
                ? "Everything asks you again"
                : "While you’re away, Ainkrad answers the requests your rules allow. The rest wait for you.")
    }
}

/// In the top bar while the person is away: the state stays in view after its toast fades, one click from back.
struct AwayChip: View {
    @Environment(DecisionsModel.self) private var model: DecisionsModel?

    var body: some View {
        if let model, let autonomy = model.autonomy, autonomy.away {
            Button {
                model.toggleAway()
            } label: {
                Label("Away", systemImage: "figure.walk.departure")
            }
            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
            .help("\(AwayWords.title(autonomy)). Click when you’re back.")
            .accessibilityLabel("Away. I’m Back")
        }
    }
}

/// What Away is doing now, what happened while the person was away, and the sessions Ainkrad stopped answering.
struct AwayNotices: View {
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        let away = model.autonomy.flatMap { $0.away ? $0 : nil }
        // Worth a card while it has something to say: what was answered, or what still waits.
        let back = model.back.flatMap { AwayWords.back($0, in: model) }
        Group {
            if let back {
                CoreNotice(symbol: "checkmark", title: "Welcome back", text: back) {
                    Button("Done") { model.back = nil }.buttonStyle(CoreButtonStyle(.secondary, size: .small))
                }
            }
            if let away {
                CoreNotice(
                    symbol: "figure.walk.departure", title: AwayWords.title(away), text: AwayWords.now(in: model),
                    tone: .caution
                ) {
                    if AwayWords.blocked(in: model) == .untrusted {
                        Button("Show in Trust") { model.show(kind: DecisionWords.permission) }
                            .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                            .help("Where Permission requests is set to Act")
                    }
                    AwayButton(prominent: true)
                }
            }
            ForEach(model.stores.sessions.records.filter { $0.answersStopped == .refused && !$0.state.isOver }) {
                session in
                CoreNotice(
                    symbol: "exclamationmark.triangle", title: "Stopped answering “\(session.title)”",
                    text: AwayWords.stopped(after: model.autonomy?.awayStop), tone: .caution)
            }
        }
        // Said, and nothing left to say: it leaves by itself, and doesn't come back with the next thing that waits.
        .onChange(of: model.back != nil && back == nil, initial: true) { _, over in if over { model.back = nil } }
    }
}

/// Words about being away.
enum AwayWords {
    /// Why nothing is answered for the person while they are away.
    enum Block { case paused, untrusted, editsOff }

    @MainActor static func blocked(in model: DecisionsModel) -> Block? {
        if model.paused == true { return .paused }
        if model.kinds.first(where: { $0.id == DecisionWords.permission })?.level != .act { return .untrusted }
        return model.autonomy?.awayEdits == true ? nil : .editsOff
    }

    /// "You’re away since 14:02", and when this Mac turned it on itself, why: it looked like the app changing state
    /// on its own (2027-01-01 walk).
    static func title(_ autonomy: Autonomy) -> String {
        let since = autonomy.awaySince.map { " since \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
        let idle = autonomy.awayBy == .idle ? ", after \(autonomy.awayAfter) min without a key or pointer" : ""
        return "You’re away\(since)\(idle)"
    }

    /// "1 AI Session needs you and 2 decisions wait", or nil when nothing does.
    static func waits(_ needing: (sessions: Int, decisions: Int)) -> String? {
        let parts = [
            needing.sessions > 0
                ? "\(needing.sessions) AI Session\(needing.sessions == 1 ? " needs" : "s need") you" : nil,
            needing.decisions > 0
                ? "\(needing.decisions) decision\(needing.decisions == 1 ? " waits" : "s wait")" : nil,
        ]
        .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " and ")
    }

    /// What Ainkrad does while the person is away, as far as the type is trusted.
    @MainActor static func now(in model: DecisionsModel) -> String {
        let waits = waits(model.needing).map { "\($0), held until you answer." } ?? "Nothing waits for you."
        let does =
            switch blocked(in: model) {
            case .paused: "Nothing is answered for you: autonomy is paused."
            case .untrusted:
                "Nothing is answered for you yet. Set Permission requests to Act, and Ainkrad allows edits inside a "
                    + "session’s folder while you’re away."
            case .editsOff: "Nothing is answered for you: answering edits is turned off in Settings."
            case nil: "Ainkrad allows edits inside a session’s folder for you. Everything else waits."
            }
        return "\(does) \(waits)"
    }

    /// What happened meanwhile and what still waits; nil when neither: nothing to welcome the person back with.
    @MainActor static func back(_ stretch: AwayStretch, in model: DecisionsModel) -> String? {
        let answered = model.answered(during: stretch)
        let waits = waits(model.needing)
        guard answered > 0 || waits != nil else { return nil }
        let minutes = max(Int(stretch.until.timeIntervalSince(stretch.since) / 60), 1)
        let did =
            answered == 0
            ? "Ainkrad answered nothing for you."
            : "Ainkrad answered \(answered) \(answered == 1 ? "request" : "requests") for you."
        let where_ = answered == 0 ? "" : " Each answer is in Recent, with its reason."
        return "Away for \(minutes) \(minutes == 1 ? "minute" : "minutes"). \(did) "
            + "\(waits.map { "\($0)." } ?? "Nothing waits.")\(where_)"
    }

    /// Why none of a session's requests is answered for the person any more. (A session that took something in
    /// from outside is stopped too, but that is most sessions sooner or later: it says so beside its request.)
    static func stopped(after refusals: Int?) -> String {
        let often = refusals.map { "\($0) times in a row" } ?? "several times in a row"
        return "You refused its requests \(often), so they all wait for you from now on."
    }
}

/// When this Mac turns Away on and off by itself.
enum IdleRule {
    /// Whether Away should change now, after `idle` seconds without a key or pointer: on once `away_after`
    /// minutes passed, off at the first input, and only an Away this rule turned on. One the person turned on
    /// stays until they turn it off.
    ///
    /// `sinceBack` is how long ago the person was last said to be back. Back holds until this Mac sees a key or
    /// pointer after it: said from another device (or a click that moved no pointer), the idle time was still
    /// over the limit and Away came on again within seconds.
    static func change(_ autonomy: Autonomy, idle: TimeInterval, sinceBack: TimeInterval? = nil) -> Bool? {
        guard autonomy.awayAfter > 0 else { return nil }
        let limit = TimeInterval(autonomy.awayAfter) * 60
        if !autonomy.away {
            let touched = sinceBack.map { idle < $0 + slack } ?? true
            return idle >= limit && touched ? true : nil
        }
        return autonomy.awayBy == .idle && idle < limit ? false : nil
    }

    /// The input that ended an idle Away is a little older than Core's answer to it: the look every few seconds,
    /// then the call.
    static let slack: TimeInterval = 30
}

extension DecisionsModel {
    /// Follows this Mac's keys and pointer until cancelled, and turns Away on and off by `IdleRule`.
    // ponytail: asks macOS how long ago the last input was, every few seconds (reading it needs no permission; an
    // event tap would). One Mac at a time: with the app open on two, each would follow its own idle time and
    // they would take turns; Core would have to hear every app's idle time to settle it.
    func watchIdle() async {
        while !Task.isCancelled {
            // Sooner while away, so the first key or pointer is noticed.
            try? await Task.sleep(for: .seconds(autonomy?.away == true ? 3 : 20))
            guard let autonomy, let anyInput = CGEventType(rawValue: ~0) else { continue }
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            let sinceBack = backAt.map { Date.now.timeIntervalSince($0) }
            if let away = IdleRule.change(autonomy, idle: idle, sinceBack: sinceBack) { await idled(away) }
        }
    }
}
