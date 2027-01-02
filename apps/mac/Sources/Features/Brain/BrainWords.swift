import AinkradKit
import AinkradUI
import Foundation

typealias MemoryKind = Components.Schemas.MemoryKind
typealias RecordHit = Components.Schemas.RecordHit

/// The Brain's words: what each kind of memory is called and how a memory's source and use read.
enum BrainWords {
    /// "212 of 600 words · 12 memories", the project's note counted apart, and what didn't fit.
    static func pageSize(_ brief: Components.Schemas.Brief) -> String {
        let memories = brief.memories == 1 ? "1 memory" : "\(brief.memories) memories"
        var size = "\(brief.words) of \(brief.page) words · \(memories)"
        if let note = brief.noteWords, note > 0 { size += " · project note: \(note) words more" }
        return brief.leftOut == 0 ? size : "\(size) · \(brief.leftOut) left out: the page is full"
    }

    static func name(_ kind: MemoryKind) -> String {
        switch kind {
        case .rule: "Rule"
        case .preference: "Preference"
        case .procedure: "How-to"
        case .decision: "Decision"
        case .fact: "Fact"
        }
    }

    /// The kinds, as a select offers them.
    static var kinds: [CoreSelectOption<MemoryKind>] {
        MemoryKind.allCases.map { CoreSelectOption($0, name($0), symbol: symbol($0)) }
    }

    /// The kind's tab: "Rules", "How-tos".
    static func plural(_ kind: MemoryKind) -> String { name(kind) + "s" }

    static func symbol(_ kind: MemoryKind) -> String {
        switch kind {
        case .rule: "checkmark.square"
        case .preference: "slider.horizontal.3"
        case .procedure: "list.bullet"
        case .decision: "arrow.triangle.branch"
        case .fact: "book"
        }
    }

    /// The sentence a prompt asks to be remembered, when it is nothing but that: "remember: …", "please remember
    /// this: …", with "everywhere" after "remember" for every project. Core's own rule (`brain/remember.rs`), kept
    /// here only to say under a prompt that it asked and nothing was saved.
    static func remembered(_ prompt: String) -> (everywhere: Bool, sentence: String)? {
        func after(_ text: Substring, _ word: String) -> Substring? {
            text.lowercased().hasPrefix(word) ? text.dropFirst(word.count) : nil
        }
        let text = Substring(prompt.trimmingCharacters(in: .whitespacesAndNewlines))
        guard var rest = after(after(text, "please ") ?? text, "remember") else { return nil }
        let everywhere = after(rest, " everywhere")
        rest = everywhere ?? rest
        guard let said = (after(rest, ":") ?? after(rest, " this:"))?.trimmingCharacters(in: .whitespaces),
            !said.contains("\n"), !said.hasSuffix("?"), said.split(separator: " ").count >= 2
        else { return nil }
        return (everywhere != nil, said.hasSuffix(".") || said.hasSuffix("!") ? said : said + ".")
    }

    /// "a rule", "a how-to": the kind in the add field's prompt.
    static func one(_ kind: MemoryKind?) -> String { kind.map { "a \(name($0).lowercased())" } ?? "a memory" }

    /// "You said it in “Fix the login redirect”": where a memory came from.
    static func source(of memory: BrainMemory) -> String {
        let session = memory.source.map { "“\($0.sessionTitle)”" }
        return switch memory.via {
        case .session: "You said it in \(session ?? "an AI Session")"
        case .suggested: "Ainkrad proposed it from \(session ?? "an AI Session")"
        case .cli: "Added with ainkrad brain remember"
        case .app: session.map { "You picked it from \($0)" } ?? "You added it here"
        }
    }

    /// "Rule · You said it in “Fix the login redirect” · 12 Dec"; for one that needs a recheck, what put it in
    /// doubt: "Fact · compose.yaml changed 30 Dec"; for an archived one, since when: "Fact · Not told since 30 Dec".
    static func line(of memory: BrainMemory) -> String {
        let kind = memory.note == true ? "Project Note" : name(memory.kind)
        let rest =
            memory.archivedAt.map { ["Not told since \(day($0))"] }
            ?? memory.recheck.map { ["\($0.file) changed \(day($0.at))"] }
        return ([kind] + (rest ?? [source(of: memory), day(memory.createdAt)])).joined(separator: " · ")
    }

    /// The state of a memory an agent's change put in doubt.
    static let recheck = "Needs recheck"

    /// What put it in doubt, and what that means until the person looks. An `archived` one is told to nobody.
    static func doubt(_ recheck: BrainMemory.RecheckPayload, archived: Bool) -> String {
        let changed = "An AI Session changed \(recheck.file) on \(day(recheck.at))."
        return archived
            ? changed
            : changed + " Until you confirm or edit this, AI Sessions are told it with its date, not as a fact."
    }

    /// The state of a memory Ainkrad proposed that no prompt needed.
    static let archived = "Archived"

    /// Why it was archived, and how it comes back.
    static func faded(_ day: Date) -> String {
        "No prompt needed it in 30 AI Sessions, so since \(Self.day(day)) no AI Session is told it. "
            + "Bring it back to have them told it again."
    }

    /// "Brought up with a prompt in 3 sessions.", once a prompt needed it.
    static func matched(_ memory: BrainMemory) -> String? {
        switch memory.matched ?? 0 {
        case 0: nil
        case 1: "Brought up with a prompt in 1 session."
        default: "Brought up with a prompt in \(memory.matched ?? 0) sessions."
        }
    }

    /// "You said it again or confirmed it 2 times.", once the person stood by it: Core counts both together.
    static func confirmed(_ memory: BrainMemory) -> String? {
        switch memory.confirmed {
        case 0: nil
        case 1: "You said it again or confirmed it once."
        default: "You said it again or confirmed it \(memory.confirmed) times."
        }
    }

    /// "Given to 14 sessions", or that no session was told it yet. One that only running sessions heard, with a
    /// prompt, was given too.
    static func use(of memory: BrainMemory) -> String {
        switch (memory.given, memory.matched ?? 0) {
        case (0, 0): "Not given yet"
        case (0, 1): "Given to 1 session, with a prompt"
        case (0, let prompts): "Given to \(prompts) sessions, with a prompt"
        case (1, _): "Given to 1 session"
        default: "Given to \(memory.given) sessions"
        }
    }

    /// Who said a line of a past session.
    static func origin(_ origin: RecordHit.OriginPayload) -> String {
        switch origin {
        case .typed: "Typed by you"
        case .pasted: "Pasted by you"
        case .agent: "The agent"
        case .tool: "A tool"
        case .file: "A file"
        case .fetched: "From the web"
        }
    }

    /// "12 Dec": a memory's day, with the year once it isn't this one.
    static func day(_ date: Date) -> String {
        let thisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(
            thisYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
    }

    /// Where a memory applies, as the person reads it.
    static let everywhere = "Everywhere"
}

extension BrainMemory {
    /// It waits for the person to stand by it: an agent's change put it in doubt, or it was archived.
    var standsToConfirm: Bool { recheck != nil || archivedAt != nil }
}
