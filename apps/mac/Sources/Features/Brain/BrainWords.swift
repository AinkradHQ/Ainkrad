import AinkradKit
import AinkradUI
import Foundation

typealias MemoryKind = Components.Schemas.MemoryKind
typealias RecordHit = Components.Schemas.RecordHit

/// The Brain's words: what each kind of memory is called and how a memory's source and use read.
enum BrainWords {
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

    /// "Rule · You said it in “Fix the login redirect” · 12 Dec".
    static func line(of memory: BrainMemory) -> String {
        [name(memory.kind), source(of: memory), day(memory.createdAt)].joined(separator: " · ")
    }

    /// "Given to 14 sessions", or that no session was told it yet.
    static func use(of memory: BrainMemory) -> String {
        switch memory.given {
        case 0: "Not given yet"
        case 1: "Given to 1 session"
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
