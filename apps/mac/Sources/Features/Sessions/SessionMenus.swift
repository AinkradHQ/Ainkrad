import AinkradKit
import AinkradUI
import Foundation

/// One of an agent's modes or models, as the agent gives it.
struct MenuChoice: Equatable {
    let id: String
    let name: String
    var note: String?
}

extension MenuChoice {
    /// One value of a running session's setting.
    init(_ choice: SessionTimeline.ConfigOption.Choice) {
        self.init(id: choice.value, name: choice.name, note: choice.description)
    }
}

/// A row of the mode menu or the model menu. `apart`: set off from the rows above it.
struct MenuRow: Equatable {
    let id: String
    let title: String
    let note: String?
    var apart = false
}

/// The agent's modes as every menu lists them, on the new-session page and in a running session: in one order (by how
/// much it may do without asking, Bypass last and apart), under one name and with one line each, whatever the agent
/// calls them. The two menus had two orders, and only one explained its rows (2027-01-01 walk).
enum ModeMenu {
    static func rows(_ modes: [MenuChoice]) -> [MenuRow] {
        let sorted = modes.enumerated().sorted { a, b in
            let (ka, kb) = (ModeKind(a.element.id).order, ModeKind(b.element.id).order)
            return ka == kb ? a.offset < b.offset : ka < kb
        }
        return sorted.enumerated().map { index, mode in
            MenuRow(
                id: mode.element.id, title: title(mode.element, among: modes),
                note: ModeWords.note(mode.element.id) ?? mode.element.note,
                apart: index > 0 && ModeKind(mode.element.id) == .bypass)
        }
    }

    /// Our word for the mode's kind ("Accept edits", never the agent's "acceptEdits" or a bare "auto"). Two modes of
    /// one kind, or a kind we have no word for, keep the agent's names.
    static func title(_ mode: MenuChoice, among modes: [MenuChoice] = []) -> String {
        let kind = ModeKind(mode.id)
        if let word = kind.word, modes.count(where: { ModeKind($0.id) == kind }) <= 1 { return word }
        let name = mode.name.isEmpty ? mode.id : mode.name
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    @MainActor static func items(
        _ modes: [MenuChoice], current: String?, enabled: Bool = true, pick: @escaping @MainActor (String) -> Void
    ) -> [CoreDropdownItem] {
        rows(modes).map { row in
            CoreDropdownItem(
                row.title, id: row.id, symbol: ModeSymbol.of(row.id), enabled: enabled, checked: row.id == current,
                note: row.note, apart: row.apart
            ) { pick(row.id) }
        }
    }
}

/// The agent's models as every menu lists them: the newest of each family first, strongest first, then the older
/// ones apart, each with a line on what it is for. The agent's own "Default" is left out where Auto stands for it:
/// the list had no order and two rows that both meant "you choose" (2027-01-01 walk).
enum ModelMenu {
    /// `auto`: the menu offers Auto, so the agent's default entry goes, unless it is `keeping` (the one in use).
    static func rows(_ models: [MenuChoice], auto: Bool, keeping: String? = nil) -> [MenuRow] {
        let listed = models.enumerated().filter { !auto || !isDefault($0.element) || $0.element.id == keeping }
        let parsed = listed.map { (offset: $0.offset, model: $0.element, parts: Parts($0.element.name)) }
        let newest = Dictionary(parsed.map { ($0.parts.family, $0.parts.version) }, uniquingKeysWith: max)
        let ranked = parsed.map { entry in
            // The agent's default leads; then the newest of each family; then what is older.
            let group = isDefault(entry.model) ? 0 : entry.parts.version < (newest[entry.parts.family] ?? 0) ? 2 : 1
            return (entry: entry, group: group)
        }
        let sorted = ranked.sorted { a, b in
            if a.group != b.group { return a.group < b.group }
            if a.group == 2, a.entry.parts.version != b.entry.parts.version {
                return a.entry.parts.version > b.entry.parts.version
            }
            let (ra, rb) = (a.entry.parts.rank, b.entry.parts.rank)
            return ra == rb ? a.entry.offset < b.entry.offset : ra < rb
        }
        return sorted.enumerated().map { index, item in
            let parts = item.entry.parts
            return MenuRow(
                id: item.entry.model.id, title: parts.title, note: item.entry.model.note ?? parts.note,
                apart: item.group == 2 && index > 0 && sorted[index - 1].group != 2)
        }
    }

    /// The title a model shows under, as its row has it.
    static func title(_ name: String) -> String { Parts(name).title }

    /// The model that answers under a choice. The agent's default entry is called "Default (recommended)" and names
    /// the model in its note ("Opus 5.5 · Best for everyday tasks"): a header reading "Default" said nothing about
    /// what ran (2027-01-01 walk).
    static func running(_ model: MenuChoice) -> String {
        let named = model.note?.split(separator: "·").first.map { $0.trimmingCharacters(in: .whitespaces) }
        // ponytail: a short first part is taken for the model's name; a sentence there keeps the entry's own title.
        guard isDefault(model), let named, !named.isEmpty, named.split(separator: " ").count <= 3 else {
            return title(model.name)
        }
        return named
    }

    private static func isDefault(_ model: MenuChoice) -> Bool {
        model.id.lowercased() == "default" || model.name.lowercased().hasPrefix("default")
    }

    /// A model's name, taken apart: "opencode/Sonnet 5.6" is Sonnet, of family "sonnet", version 5.6, from opencode.
    private struct Parts {
        let title: String
        let family: String
        let version: Double
        let provider: String?

        init(_ name: String) {
            let pieces = name.split(separator: "/", maxSplits: 1).map(String.init)
            provider = pieces.count == 2 ? pieces[0] : nil
            let text = (pieces.last ?? name).trimmingCharacters(in: .whitespaces)
            let number = text.ranges(of: /\d+(?:\.\d+)?/).last
            var rest = text
            if let number { rest.removeSubrange(number) }
            title = text
            version = number.flatMap { Double(text[$0]) } ?? 0
            family = rest.lowercased().split(separator: " ").joined(separator: " ")
        }

        private static let known: [(word: String, note: String)] = [
            ("fable", "Strongest: the hardest work"), ("opus", "Deep work across many files"),
            ("sonnet", "Balanced: everyday coding"), ("haiku", "Fastest: small, clear tasks"),
        ]

        private var place: Int? { Self.known.firstIndex { family.hasPrefix($0.word) } }
        /// Strongest first among the families we know; the others keep the agent's order after them.
        var rank: Int { place ?? Self.known.count }
        var note: String? { place.map { Self.known[$0].note } ?? provider }
    }
}
