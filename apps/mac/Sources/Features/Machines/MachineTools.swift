import AinkradKit
import Foundation

/// The tools a machine looks for and a project may need, by command, in the order they are listed.
enum MachineTools {
    static let all = ["git", "gh", "go", "node", "pnpm", "cargo", "python3", "swift", "docker", "make"]
    private static let names = [
        "go": "Go", "node": "Node", "cargo": "Rust", "python3": "Python", "swift": "Swift", "docker": "Docker",
    ]
    private static let brew = [
        "git": "git", "gh": "gh", "go": "go", "node": "node", "pnpm": "pnpm", "cargo": "rust", "python3": "python",
        // The `docker` formula is the command-line client alone; Docker Desktop brings the engine.
        "docker": "docker-desktop", "make": "make",
    ]
    private static let apt = [
        "git": "git", "gh": "gh", "go": "golang", "node": "nodejs", "cargo": "cargo", "python3": "python3",
        "docker": "docker.io", "make": "make",
    ]

    static func name(_ command: String) -> String { names[command] ?? command }

    /// "Go, Node and Docker".
    static func list(_ commands: [String]) -> String { NewProjectDraft.list(commands.map(name)) }

    /// "No Go and Docker".
    static func missing(_ commands: [String]) -> String { "No \(list(commands))" }

    /// What of `needs` isn't among a machine's `tools`. An older machine doesn't say its tools: nothing is claimed.
    static func lacks(_ needs: [String], tools: [String]?) -> [String] {
        guard let tools else { return [] }
        return needs.filter { !tools.contains($0) }
    }

    /// Whether a machine is known to have every one of `needs`, so it can be named as the place to go.
    static func hasAll(_ needs: [String], _ runner: Runner) -> Bool {
        runner.tools != nil && lacks(needs, tools: runner.tools).isEmpty
    }

    /// How a machine stands to a project's needs, as its option says it; nil without needs or tools to compare.
    static func standing(_ needs: [String], tools: [String]?) -> String? {
        guard !needs.isEmpty, tools != nil else { return nil }
        let lacking = lacks(needs, tools: tools)
        return lacking.isEmpty ? "Has \(list(needs))" : missing(lacking)
    }

    /// The needs with `command` added or taken out, in the list's order.
    static func toggled(_ command: String, in needs: [String]) -> [String] {
        all.filter { needs.contains($0) != ($0 == command) }
    }

    /// "pnpm isn’t in it": what of `commands` the install line leaves out on this platform; nil when it covers all.
    static func leftOut(_ commands: [String], platform: String) -> String? {
        let left = commands.filter { installLine([$0], platform: platform) == nil }
        guard !left.isEmpty else { return nil }
        return "\(list(left)) \(left.count == 1 ? "isn’t" : "aren’t") in it"
    }

    /// The one line that installs these tools on a machine of this platform; nil when none has a package there.
    // ponytail: every Linux is taken to have apt; ask the machine for its package manager when one without it joins.
    static func installLine(_ commands: [String], platform: String) -> String? {
        let mac = platform.hasPrefix("macos")
        let packages = commands.compactMap { (mac ? brew : apt)[$0] }
        guard !packages.isEmpty else { return nil }
        return (mac ? "brew install " : "sudo apt install ") + packages.joined(separator: " ")
    }
}

extension Project {
    /// The tools its AI Sessions need, git aside: it is always needed and never shown as a need, though a list set by
    /// another client may hold it.
    var toolNeeds: [String] { (needs ?? []).filter { $0 != "git" } }
}
