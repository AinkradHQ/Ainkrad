import AinkradKit
import Foundation

/// Decisions' words: what a kind is called, the sentence that says why a choice was made, and what each stage of the
/// route did. All from the record Core keeps, so the screen never claims more than was recorded.
enum DecisionWords {
    static let machine = "session.machine"
    static let account = "session.account"
    /// Whether a lesson the Brain wrote is kept as a memory. Its subject is the suggestion, not an AI Session.
    static let keep = "brain.keep"
    private static let keepOption = "keep"

    /// The four stages a decision can pass, in order. A decision is made at the first that settles it.
    enum Stage: Int, CaseIterable {
        case rules, scoring, model, you

        var title: String {
            switch self {
            case .rules: "Rules"
            case .scoring: "Scoring"
            case .model: "Model"
            case .you: "You"
            }
        }

        var symbol: String {
            switch self {
            case .rules: "lock"
            case .scoring: "chart.bar"
            case .model: "sparkles"
            case .you: "hand.raised"
            }
        }
    }

    // MARK: Kinds

    /// A kind's short name; Core's own title for one this app doesn't know yet.
    static func name(of kind: String, in kinds: [DecisionKind]) -> String {
        switch kind {
        case machine: "Machine for a session"
        case account: "Account for a session"
        case keep: "Lesson to remember"
        default: kinds.first { $0.id == kind }?.title ?? kind
        }
    }

    static func symbol(of kind: String) -> String {
        switch kind {
        case machine: "rectangle.split.1x2"
        case account: "key"
        case keep: Route.brain.symbol
        default: "signpost.right.and.left"
        }
    }

    static func title(_ level: Components.Schemas.DecisionLevel) -> String {
        switch level {
        case .watch: "Watch"
        case .suggest: "Suggest"
        case .act: "Act"
        }
    }

    static func help(_ level: Components.Schemas.DecisionLevel) -> String {
        switch level {
        case .watch: "Ainkrad only records what it would pick. Nothing is checked: checks start at Suggest"
        case .suggest: "Ainkrad asks you when there is more than one option"
        case .act: "Ainkrad does it, and still asks you about a few as a spot check"
        }
    }

    // MARK: Lessons

    /// "You said it again in “Fix the install”": why the Brain proposes a lesson.
    static func signal(of suggestion: BrainSuggestion) -> String {
        let what =
            switch suggestion.signal {
            case ._repeat: "You said it again"
            case .remember: "You asked to remember it"
            case .correction: "You corrected the agent"
            }
        return suggestion.source.map { "\(what) in “\($0.sessionTitle)”" } ?? what
    }

    /// The person's own reason and the memory it would replace, or be told in place of in its project, when there
    /// is any.
    static func detail(of suggestion: BrainSuggestion) -> String? {
        let lines = [
            suggestion.why.map { "Why: \($0)" }, suggestion.replaces.map { "Replaces “\($0)”" },
            suggestion.insteadOf.map { "Here, in place of “\($0)”, which every other project is still told" },
        ]
        return lines.allSatisfy { $0 == nil } ? nil : lines.compactMap(\.self).joined(separator: "\n")
    }

    // MARK: Evidence

    /// "At least 95% right", once enough was checked for the bound to mean something.
    static func headline(_ evidence: Components.Schemas.DecisionEvidence) -> String {
        switch evidence.checked {
        case 0: "Nothing checked yet"
        case ..<20: "\(evidence.right) of \(evidence.checked) right so far"
        default: "At least \(evidence.atLeast)% right"
        }
    }

    static func progress(_ evidence: Components.Schemas.DecisionEvidence) -> String {
        evidence.checked >= evidence.needed
            ? "\(evidence.checked) checked" : "\(evidence.checked) of \(evidence.needed) checked"
    }

    /// What counted as a check of `kind`. A lesson's pick is always shown, so every answer to one counts.
    static func checked(_ kind: DecisionKind) -> String {
        kind.id == keep
            ? "checked decisions were right."
            : "checked decisions were right. Agreeing with a pick you were shown never counts."
    }

    /// What stands between a kind and acting.
    static func notReady(_ kind: DecisionKind) -> String {
        let evidence = kind.evidence
        let missing = evidence.needed - evidence.checked
        if missing > 0 {
            return "\(missing) more checked \(missing == 1 ? "decision" : "decisions") before it can act."
        }
        return "It can act once it is at least \(evidence.target)% right. Now: at least \(evidence.atLeast)%."
    }

    // MARK: A decision

    /// The options that can be used, Ainkrad's pick first.
    static func options(of decision: CoreDecision) -> [Components.Schemas.DecisionCandidate] {
        let usable = decision.candidates.filter { $0.rejected == nil }
        guard decision.asked == .suggest else { return usable }
        return usable.filter { $0.id == decision.pick } + usable.filter { $0.id != decision.pick }
    }

    static func label(_ id: String?, in decision: CoreDecision) -> String? {
        decision.candidates.first { $0.id == id }?.label
    }

    /// The question a waiting decision asks, about `subject`: the AI Session, or the lesson's sentence.
    static func question(_ decision: CoreDecision, subject: String) -> String {
        let spot = decision.asked == .spot
        switch decision.kind {
        case keep:
            // The sentence ends in a stop of its own.
            let sentence = subject.hasSuffix(".") ? String(subject.dropLast()) : subject
            return spot ? "Ainkrad kept “\(sentence)” by itself. Keep it?" : "Keep “\(sentence)”?"
        case machine:
            return spot
                ? "Which machine would you have picked for “\(subject)”?" : "Which machine should “\(subject)” run on?"
        case account:
            return spot
                ? "Which account would you have picked for “\(subject)”?" : "Which account should “\(subject)” use?"
        default:
            return spot ? "What would you have picked for “\(subject)”?" : "What should “\(subject)” get?"
        }
    }

    /// Under a question whose pick isn't marked: what Ainkrad did already, or that it has a pick.
    static func unshown(_ decision: CoreDecision) -> String {
        switch (decision.asked, decision.kind) {
        case (.spot, keep): "It is saved already. Skip takes it back, unless you changed it since."
        case (.spot, _): "Ainkrad already acted. Its pick shows after you answer."
        default: "Ainkrad has a pick. It shows after you answer."
        }
    }

    /// What happened, in one line: "Ran … on build-box". The parts in bold are `subject` and the option's name.
    static func line(_ decision: CoreDecision, subject: String) -> AttributedString {
        var bold = AttributeContainer()
        bold.inlinePresentationIntent = .stronglyEmphasized
        let name = AttributedString(subject, attributes: bold)
        if decision.kind == keep {
            // Without a subject no sentence came of the turn.
            guard decision.subject != nil else { return AttributedString("Passed on something you typed") }
            // A spot check that said no: the save is taken back, unless the person changed it since.
            let no = decision.asked == .spot && decision.answer != nil && decision.answer != keepOption
            return AttributedString(no ? "You said no to " : decision.chosen == keepOption ? "Kept " : "Skipped ")
                + name
        }
        guard let chosen = label(decision.chosen, in: decision) else {
            return AttributedString("Couldn’t choose for ") + name
        }
        let option = AttributedString(chosen, attributes: bold)
        switch decision.kind {
        case machine: return AttributedString("Ran ") + name + AttributedString(" on ") + option
        case account: return AttributedString("Used ") + option + AttributedString(" for ") + name
        default: return AttributedString("Chose ") + option + AttributedString(" for ") + name
        }
    }

    /// Why, in one sentence.
    static func why(_ decision: CoreDecision) -> String {
        if let blocked = decision.blocked { return blocked }
        if decision.kind == keep { return whyKept(decision) }
        if decision.decider == "human" {
            guard let pick = label(decision.pick, in: decision), decision.pick != decision.chosen else {
                return decision.pick == nil
                    ? "You asked for it." : "You asked for it. Ainkrad would have picked the same."
            }
            return "You asked for it. Ainkrad would have picked \(pick)."
        }
        if let answer = decision.answer, answer != decision.pick, let pick = label(decision.pick, in: decision) {
            return decision.asked == .spot
                ? "It picked \(pick); you would have picked another." : "You chose it over \(pick)."
        }
        guard let pick = decision.candidates.first(where: { $0.id == decision.pick }) else { return "" }
        if options(of: decision).count == 1 { return "The only one that can be used now." }
        return reason(pick, kind: decision.kind)
    }

    /// Why a lesson was kept, skipped or never written.
    private static func whyKept(_ decision: CoreDecision) -> String {
        if let refused = decision.candidates.first(where: { $0.id == keepOption })?.rejected { return "\(refused)." }
        guard let answer = decision.answer else {
            return decision.level == .act
                ? "It reads as an instruction that lasts, in your words alone."
                : "It reads as an instruction that lasts."
        }
        if decision.asked == .spot {
            return answer == keepOption ? "You kept it." : "You said no. It isn’t proposed again."
        }
        return answer == keepOption ? "You kept it." : "You skipped it. It isn’t proposed again."
    }

    /// Why one option won, from its scores.
    private static func reason(_ candidate: Components.Schemas.DecisionCandidate, kind: String) -> String {
        let scores = Dictionary(
            (candidate.scores ?? []).map { ($0.name, $0.value) }, uniquingKeysWith: { first, _ in first })
        switch kind {
        case machine:
            return scores["ran_project"] == 1 ? "Most free slots, and it ran this project before." : "Most free slots."
        case account:
            return "First in your order among the accounts that can be used now."
        default:
            return "It scored highest."
        }
    }

    /// An option's own line: why it was ruled out, or how it scored.
    static func note(_ candidate: Components.Schemas.DecisionCandidate, kind: String) -> String {
        if let rejected = candidate.rejected { return rejected }
        if kind == keep { return candidate.id == keepOption ? "New sessions are told it" : "It isn’t proposed again" }
        return (candidate.scores ?? []).compactMap { score in
            switch (kind, score.name) {
            case (machine, "free_slots"): score.value == 1 ? "1 free slot" : "\(score.value) free slots"
            case (machine, "ran_project"): score.value == 1 ? "ran this project" : nil
            case (account, "priority"): "Number \(-score.value) in your order"
            default: "\(score.name.replacingOccurrences(of: "_", with: " ")) \(score.value)"
            }
        }
        .joined(separator: " · ")
    }

    /// The stage that settled the decision.
    static func stage(_ decision: CoreDecision) -> Stage {
        if decision.decider == "human" || decision.answer != nil || decision.open && decision.asked != .spot {
            return .you
        }
        return decision.chosen == nil || options(of: decision).count == 1 ? .rules : .scoring
    }

    /// What each stage did, in order.
    static func notes(_ decision: CoreDecision) -> [String] {
        let out = decision.candidates.count { $0.rejected != nil }
        let count = decision.candidates.count
        let rules = "\(count) \(count == 1 ? "option" : "options"), \(out == 0 ? "none" : "\(out)") ruled out"
        let scoring: String
        if decision.decider == "human" {
            scoring = "Not needed: you asked for one"
        } else if count - out < 2 {
            scoring = "Not needed"
        } else {
            scoring =
                switch decision.kind {
                case account: "Highest in your order wins"
                case keep: "A sentence that lasts is kept"
                default: "Free slots first, then a machine that knows the project"
                }
        }
        return [rules, scoring, model(decision), you(decision)]
    }

    /// What a model did: only a lesson is worded by one.
    private static func model(_ decision: CoreDecision) -> String {
        decision.kind == keep && decision.subject != nil ? "The writer worded it from what you typed" : "Not needed"
    }

    private static func you(_ decision: CoreDecision) -> String {
        if decision.decider == "human" { return "You asked for \(label(decision.chosen, in: decision) ?? "it")" }
        switch (decision.asked, decision.open) {
        case (.suggest, true): return "You are asked: this type is on Suggest"
        case (.blind, true): return "You are asked: this is a blind check"
        case (.spot, true): return "Spot check: you are asked what you would have picked"
        case (.spot, false):
            return decision.right == true ? "Spot check: you picked the same" : "Spot check: you picked another"
        case (.blind, false):
            return decision.right == true ? "Blind check: you picked the same" : "Blind check: you picked another"
        case (.suggest, false):
            return decision.answer == decision.pick ? "You accepted the suggestion" : "You chose another"
        case (nil, _): return decision.level == .watch ? "Not asked: this type only watches" : "Not asked"
        }
    }
}
