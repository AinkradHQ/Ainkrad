import Foundation
import SwiftUI

/// The shelf's project filter: every host, the hosts of one project, or those in no project. A host can be in several
/// projects, so it shows under each of them.
enum HostFilter: Hashable, Sendable {
    case all
    case project(String)
    case none

    /// How the last one is kept (`Prefs.hostsFilter`): "all", "none" or "project:<id>".
    var raw: String {
        switch self {
        case .all: "all"
        case .none: "none"
        case .project(let id): "project:\(id)"
        }
    }

    init(raw: String) {
        if raw == "none" {
            self = .none
        } else if raw.hasPrefix("project:") {
            self = .project(String(raw.dropFirst("project:".count)))
        } else {
            self = .all
        }
    }

    func includes(_ host: HostItem) -> Bool {
        switch self {
        case .all: true
        case .none: host.fields.projects.isEmpty
        case .project(let id): host.fields.projects.contains(id)
        }
    }
}

/// The shelf's rules: which hosts show under a filter and a search, and how they sit on their group's shelf.
enum HostShelf {
    /// One group's shelf.
    struct Shelf: Identifiable, Equatable {
        let group: String
        let hosts: [HostItem]
        var id: String { group }
    }

    /// Hosts that pass the filter and match the search (name, address, group), on one shelf per group, groups and
    /// hosts by name. A group with none showing is left out.
    static func shelves(_ hosts: [HostItem], filter: HostFilter, query: String = "") -> [Shelf] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = hosts.filter { host in
            filter.includes(host)
                && (q.isEmpty
                    || [host.name, HostWords.target(host.fields), host.group].joined(separator: " ").lowercased()
                        .contains(q))
        }
        return Dictionary(grouping: shown, by: \.group)
            .map { group, hosts in
                Shelf(
                    group: group, hosts: hosts.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                )
            }
            .sorted { $0.group.localizedStandardCompare($1.group) == .orderedAscending }
    }

    /// Every host in shelf order: what ← → walk.
    static func order(_ shelves: [Shelf]) -> [HostItem] { shelves.flatMap(\.hosts) }

    /// How many hosts a filter shows (the tile's count).
    static func count(_ hosts: [HostItem], _ filter: HostFilter) -> Int { hosts.count(where: filter.includes) }

    /// The groups hosts are in, by name: Add Host's group menu.
    static func groups(_ hosts: [HostItem]) -> [String] {
        Set(hosts.map(\.group)).filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// Hosts' own keys, in one table: the binding and the words shown for it, wherever they show (hidden buttons, menus,
/// key hints, help).
enum HostKey {
    /// `add`: ⌘N in Hosts (File's New item adds a host while Hosts is in front, so the key keeps working there).
    case find, back, openPage, edit, delete, connect, add

    var combo: KeyCombo {
        switch self {
        case .find: KeyCombo("f", [.command, .option])
        case .back: KeyCombo("[")
        case .openPage: KeyCombo("down")
        case .edit: KeyCombo("e")
        case .delete: KeyCombo("delete")
        case .connect: KeyCombo("return", [])
        case .add: KeyCombo("n")
        }
    }

    var shortcut: KeyboardShortcut { combo.shortcut }
    /// "⌘↓".
    var keys: String { combo.display }
    /// " (⌘↓)", for a help text.
    var help: String { " (\(keys))" }
}
