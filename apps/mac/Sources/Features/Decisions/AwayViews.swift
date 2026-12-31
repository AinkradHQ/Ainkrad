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

/// What Away is doing now, what happened while the person was away, and the sessions Ainkrad stopped answering.
struct AwayNotices: View {
    @Environment(DecisionsModel.self) private var model

    var body: some View {
        if let stretch = model.back {
            CoreNotice(symbol: "checkmark", title: "Welcome back", text: AwayWords.back(stretch, in: model)) {
                Button("Done") { model.back = nil }.buttonStyle(CoreButtonStyle(.secondary, size: .small))
            }
        }
        if model.autonomy?.away == true {
            CoreNotice(
                symbol: "figure.walk.departure", title: "You’re away", text: AwayWords.now(in: model), tone: .caution
            ) { AwayButton(prominent: true) }
        }
        ForEach(model.stores.sessions.records.filter { $0.answersStopped == .refused && !$0.state.isOver }) { session in
            CoreNotice(
                symbol: "exclamationmark.triangle", title: "Stopped answering “\(session.title)”",
                text: AwayWords.stopped(after: model.autonomy?.awayStop), tone: .caution)
        }
    }
}

/// Words about being away.
enum AwayWords {
    /// What Ainkrad does while the person is away, as far as the type is trusted.
    @MainActor static func now(in model: DecisionsModel) -> String {
        let waiting = model.waiting.count { $0.open }
        let waits =
            waiting == 0
            ? "Nothing waits for you." : "\(waiting) \(waiting == 1 ? "waits" : "wait") for you, held until you answer."
        let acts = model.kinds.first { $0.id == DecisionWords.permission }?.level == .act
        let why: String? =
            if model.paused == true {
                "autonomy is paused"
            } else if !acts {
                "Permission requests has to act first"
            } else if model.autonomy?.awayEdits != true {
                "answering edits is turned off in Settings"
            } else {
                nil
            }
        if let why { return "Nothing is answered for you: \(why). \(waits)" }
        return "Ainkrad allows edits inside a session’s folder for you. Everything else waits. \(waits)"
    }

    @MainActor static func back(_ stretch: AwayStretch, in model: DecisionsModel) -> String {
        let minutes = max(Int(stretch.until.timeIntervalSince(stretch.since) / 60), 1)
        let answered = model.answered(during: stretch)
        let waiting = model.waiting.count { $0.open }
        let did =
            answered == 0
            ? "Ainkrad answered nothing for you"
            : "Ainkrad answered \(answered) \(answered == 1 ? "request" : "requests") for you"
        let waits = waiting == 0 ? "nothing waits" : "\(waiting) \(waiting == 1 ? "waits" : "wait")"
        let where_ = answered == 0 ? "" : " Each answer is in Recent, with its reason."
        return "Away for \(minutes) \(minutes == 1 ? "minute" : "minutes"). \(did), and \(waits).\(where_)"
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
    static func change(_ autonomy: Autonomy, idle: TimeInterval) -> Bool? {
        guard autonomy.awayAfter > 0 else { return nil }
        let limit = TimeInterval(autonomy.awayAfter) * 60
        if !autonomy.away { return idle >= limit ? true : nil }
        return autonomy.awayBy == .idle && idle < limit ? false : nil
    }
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
            if let away = IdleRule.change(autonomy, idle: idle) { await idled(away) }
        }
    }
}
