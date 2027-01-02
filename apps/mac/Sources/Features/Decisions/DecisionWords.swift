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
    /// Which model an AI Session on Auto gets, and gets moved to when it is stuck.
    static let model = "session.model"
    /// Whether a session's permission request is allowed once for the person, or waits for them.
    static let permission = "ask.permission"
    static let allow = "allow"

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
        case model: "Model on Auto"
        case permission: "Permission requests"
        default: kinds.first { $0.id == kind }?.title ?? kind
        }
    }

    static func symbol(of kind: String) -> String {
        switch kind {
        case machine: "rectangle.split.1x2"
        case account: "key"
        case keep: Route.brain.symbol
        case model: "cpu"
        case permission: "hand.raised"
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

    /// What stands between a kind and acting, and how long that takes at `pace` checked decisions a day.
    static func notReady(_ kind: DecisionKind, pace: Double = 0) -> String {
        let evidence = kind.evidence
        let missing = evidence.needed - evidence.checked
        if missing > 0 {
            let more = "\(missing) more checked \(missing == 1 ? "decision" : "decisions") before it can act"
            guard pace > 0 else { return "\(more)." }
            let days = Int((Double(missing) / pace).rounded(.up))
            let span =
                switch days {
                case ...1: "a day"
                case ..<14: "\(days) days"
                case ..<60: "\((days + 3) / 7) weeks"
                default: "\((days + 15) / 30) months"
                }
            return "\(more): about \(span) at your pace."
        }
        return "It can act once it is at least \(evidence.target)% right. Now: at least \(evidence.atLeast)%."
    }

    /// How many decisions of `kind` the person checked a day, over the last two weeks.
    // ponytail: counted from the decisions this Mac holds (the newest few hundred). Core could say it exactly.
    static func pace(of kind: DecisionKind, in decisions: [CoreDecision], now: Date = .now) -> Double {
        let span: TimeInterval = 14 * 86_400
        let checked = decisions.count { $0.kind == kind.id && $0.right != nil && now.timeIntervalSince($0.at) < span }
        return Double(checked) / 14
    }

    // MARK: A decision

    /// The options that can be used: Ainkrad's pick first when it is shown.
    static func options(of decision: CoreDecision) -> [Components.Schemas.DecisionCandidate] {
        let usable = decision.candidates.filter { $0.rejected == nil }
        guard decision.asked == .suggest else {
            // Its pick is hidden: where a session starts is listed by name, so the order gives no hint of it.
            guard [machine, account, model].contains(decision.kind) else { return usable }
            return usable.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        }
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
        case model:
            return spot
                ? "Which model would you have picked for “\(subject)”?" : "Which model should “\(subject)” start on?"
        case permission:
            // Only an edit inside the session's folder is ever put to the person here.
            return spot
                ? "Ainkrad let “\(subject)” edit files in its folder. Would you have?"
                : "Let “\(subject)” edit files in its folder?"
        default:
            return spot ? "What would you have picked for “\(subject)”?" : "What should “\(subject)” get?"
        }
    }

    /// After a blind answer: whether Ainkrad picked the same.
    static func reveal(_ decision: CoreDecision) -> String {
        decision.right == true
            ? "Ainkrad picked the same." : "Ainkrad picked \(label(decision.pick, in: decision) ?? "another option")."
    }

    /// Under a question whose pick isn't marked: what Ainkrad did already, or that it has a pick.
    static func unshown(_ decision: CoreDecision) -> String {
        switch (decision.asked, decision.kind) {
        case (.spot, keep): "It is saved already. Skip takes it back, unless you changed it since."
        case (.spot, permission): "The edit is made already. Rewind in its session takes it back."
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
        if decision.kind == permission {
            // What Ainkrad allowed stays what happened, whatever a check of it said afterwards.
            let allowed =
                decision.level == .act && decision.chosen == allow
                && (decision.answer == nil || decision.asked == .spot)
            let words =
                switch decision.answer {
                case _ where allowed: ("Allowed ", " while you were away")
                // They answered it themselves, here or in its session.
                case allow?: ("You allowed ", "")
                case _?: ("You said no to ", "")
                case nil: ("Left ", " for you")
                }
            // A command is named (four rows read "a request of …" with nothing to tell them apart, 2027-01-01 walk).
            var what = AttributedString(allowed ? "an edit by " : "a request of ")
            if let command = decision.about {
                var code = AttributeContainer()
                code.inlinePresentationIntent = .code
                what = AttributedString(command, attributes: code) + AttributedString(" in ")
            }
            return AttributedString(words.0) + what + name + AttributedString(words.1)
        }
        guard let chosen = label(decision.chosen, in: decision) else {
            return AttributedString("Couldn’t choose for ") + name
        }
        let option = AttributedString(chosen, attributes: bold)
        switch decision.kind {
        case model:
            // A model the person chose stays where it is: only that it got stuck is recorded.
            if stuck(decision), decision.decider == "human" {
                return name + AttributedString(" got stuck on ") + option
            }
            let did = decision.level == .act || decision.answer != nil || decision.decider == "human"
            let verb =
                switch (stuck(decision), did) {
                case (true, true): "Moved "
                case (true, false): "Would move "
                case (false, true): "Started "
                case (false, false): "Would start "
                }
            return AttributedString(verb) + name + AttributedString(stuck(decision) ? " to " : " on ") + option
        case machine: return AttributedString("Ran ") + name + AttributedString(" on ") + option
        case account: return AttributedString("Used ") + option + AttributedString(" for ") + name
        default: return AttributedString("Chose ") + option + AttributedString(" for ") + name
        }
    }

    /// Why, in one sentence.
    static func why(_ decision: CoreDecision) -> String {
        if let blocked = decision.blocked { return blocked }
        if decision.kind == keep { return whyKept(decision) }
        if decision.kind == permission { return whyAllowed(decision) }
        if decision.kind == model, stuck(decision) {
            guard decision.decider == "human" else { return "Its last 3 steps failed on the model it had." }
            let pick = label(decision.pick, in: decision).map { " Ainkrad would have moved it to \($0)." } ?? ""
            return "Its last 3 steps failed. You chose its model, so it stays.\(pick)"
        }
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
        // A machine picked for its tools may not be the freest one.
        let lacking = { (option: Components.Schemas.DecisionCandidate) in
            option.scores?.contains { $0.name == "has_tools" && $0.value == 0 } == true
        }
        if decision.kind == machine, !lacking(pick), options(of: decision).contains(where: lacking) {
            return "It isn’t missing a tool the project needs, and another machine is."
        }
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

    /// Why a request was allowed, or left for the person: what spoke against allowing it, when anything did.
    private static func whyAllowed(_ decision: CoreDecision) -> String {
        if let against = decision.candidates.first(where: { $0.id == allow })?.rejected { return "\(against)." }
        // Put to the person or answered for them: only an edit inside the session's folder ever is.
        return decision.level == .act || decision.asked != nil
            ? "It only edits files inside its folder, and none that runs by itself."
            : "Nothing spoke against allowing it once."
    }

    /// The session in which an open permission request is answered, and only there: Decisions shows neither the whole
    /// command nor the diff or file. A spot check answers no request: its edit is made.
    static func sessionToAnswerIn(_ decision: CoreDecision) -> String? {
        decision.kind == permission && decision.open && decision.asked != .spot ? decision.subject : nil
    }

    /// Ainkrad's pick for the request `session` waits on, when it may show: the newest decision about one of its
    /// requests, while nobody answered it. A request put to the person as a decision stays hidden, as in Waiting:
    /// their answer is what checks the pick. So this is a command's.
    // ponytail: a decision doesn't name its request, only its command (`pick(for:command:in:)` checks that). Core
    // would have to send the request's id with the decision to name it.
    static func pick(for session: String, in decisions: [CoreDecision]) -> CoreDecision? {
        let newest = decisions.filter { $0.kind == permission && $0.subject == session }.max { $0.at < $1.at }
        guard let newest, newest.answer == nil, !newest.open, newest.level == .suggest, newest.pick != nil else {
            return nil
        }
        return newest
    }

    /// `pick`, beside the request that shows `command`, only when it is about that request: Core names a command's
    /// decision by its first line, at most 200 characters (`about`), and a file change's by nothing.
    static func pick(for session: String, command: String?, in decisions: [CoreDecision]) -> CoreDecision? {
        let about = command.map { command in
            var line = command.unicodeScalars.prefix { $0 != "\n" }
            if line.last == "\r" { line = line.dropLast() }
            return String(String.UnicodeScalarView(line.prefix(200)))
        }
        return pick(for: session, in: decisions).flatMap { $0.about == about ? $0 : nil }
    }

    /// A lesson shows once its sentence is loaded: it is never asked about unseen.
    @MainActor static func shows(_ decision: CoreDecision, in stores: CoreStores) -> Bool {
        decision.kind != keep || decision.subject.flatMap { stores.suggestions[$0] } != nil
    }

    /// The pick's reason, beside a session's request.
    static func pickLine(_ decision: CoreDecision) -> String {
        "\(decision.pick == allow ? "Allow once." : "Ainkrad leaves this one to you.") \(whyAllowed(decision))"
    }

    /// A `session.model` decision made because its session got stuck: only then is a model ruled out.
    static func stuck(_ decision: CoreDecision) -> Bool {
        decision.kind == model && decision.candidates.contains { $0.rejected != nil }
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
        case model:
            return scores["fit"] == 3
                ? "A small task of a kind that went well on a faster model."
                : "The strongest model its agent offers."
        default:
            return "It scored highest."
        }
    }

    /// An option's own line: why it was ruled out, or how it scored.
    static func note(_ candidate: Components.Schemas.DecisionCandidate, kind: String) -> String {
        if let rejected = candidate.rejected { return rejected }
        if kind == keep { return candidate.id == keepOption ? "New sessions are told it" : "It isn’t proposed again" }
        if kind == permission { return candidate.id == allow ? "This one request" : "It stays open in its session" }
        return (candidate.scores ?? []).compactMap { score in
            switch (kind, score.name) {
            case (machine, "free_slots"): score.value == 1 ? "1 free slot" : "\(score.value) free slots"
            case (machine, "ran_project"): score.value == 1 ? "ran this project" : nil
            case (machine, "has_memory"): score.value == 1 ? nil : "short of memory"
            case (machine, "has_tools"): score.value == 1 ? nil : "missing a needed tool"
            case (account, "priority"): "Number \(-score.value) in your order"
            case (model, "fit"):
                ["Fastest", "Balanced", "Strongest", "Fits a small task"][Int(min(max(score.value, 0), 3))]
            case (model, _): nil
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
        if decision.model?.live == true { return .model }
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
                case model: "The strongest, or a faster one for a small task that went well"
                case permission: "Allowed once when nothing speaks against it"
                default: "Free slots first, then a machine that knows the project"
                }
        }
        return [rules, scoring, model(decision), you(decision)]
    }

    /// What a model did: a decision model's yes or no when the kind has one, and a lesson is worded by one.
    private static func model(_ decision: CoreDecision) -> String {
        if let said = decision.model {
            return "\(said.name) was \(said.yes)% sure of yes" + (said.live ? ", and decided" : ": only recorded")
        }
        return decision.kind == keep && decision.subject != nil
            ? "The writer worded it from what you typed" : "Not needed"
    }

    private static func you(_ decision: CoreDecision) -> String {
        if decision.decider == "human" { return "You asked for \(label(decision.chosen, in: decision) ?? "it")" }
        // A request left to the person is answered on its card, not here: Ainkrad's pick and their answer are two
        // things, and "Not asked" beside "You said no" read as one muddled story.
        if decision.kind == permission, decision.asked == nil, let answer = decision.answer {
            return answer == allow ? "You allowed it in its session" : "You said no in its session"
        }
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
