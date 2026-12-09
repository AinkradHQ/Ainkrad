import AinkradUI
import Foundation
import Observation

/// One thing the shell lists by name: an open question, a running AI Session or a project.
struct ShellItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    /// The quiet second line: "Harbor · claude · studio".
    let detail: String
}

/// The Core link as the title row's Core button shows it.
enum CoreLink: Equatable, Sendable {
    case notConnected, connected, reconnecting, updateCore

    var label: String {
        switch self {
        case .notConnected: "Not connected"
        case .connected: "Connected"
        case .reconnecting: "Reconnecting…"
        case .updateCore: "Update Core"
        }
    }
}

/// A sidebar item's one badge.
struct NavBadge: Equatable, Sendable {
    let text: String
    /// Amber: open questions wait for the person.
    let needsYou: Bool
}

/// The shell's state: where the person is, what is open, and the live counts. Every count is optional: nil means
/// nobody knows yet (no Core, no store), and the item that shows it hides. The stores (E2-2, E2-4) fill them; there
/// is no sample data outside the debug `-shellPreview` launch argument.
@MainActor @Observable
final class ShellModel {
    var route: Route = .home
    var launcherOpen = false {
        didSet {
            if launcherOpen {
                glanceOpen = false
                coreMenuOpen = false
            }
        }
    }
    var glanceOpen = false { didSet { if glanceOpen { coreMenuOpen = false } } }
    var coreMenuOpen = false { didSet { if coreMenuOpen { glanceOpen = false } } }
    var toast: ToastItem?

    var asks: [ShellItem]?
    var running: [ShellItem]?
    var projects: [ShellItem]?
    var machinesOnline: Int?
    var machinesTotal: Int?
    var link: CoreLink = .notConnected
    /// The Core's address and version for the Core menu; each row hides while unknown.
    var coreAddress: String?
    var coreVersion: String?

    func go(_ route: Route) {
        self.route = route
        launcherOpen = false
        glanceOpen = false
        coreMenuOpen = false
    }

    func perform(_ action: ShellAction) {
        launcherOpen = false
        switch action {
        case .newSession: say("New AI Session isn't built yet")
        case .newSessionAdvanced: say("New AI Session (advanced) isn't built yet")
        case .addMachine: say("Add machine isn't built yet")
        case .newProject: say("New project isn't built yet")
        case .answer(let id, let allow):
            // The answer goes to Core with E2-4; the list then follows the store.
            asks?.removeAll { $0.id == id }
            say(allow ? "Allowed once" : "Rejected")
        }
    }

    private func say(_ message: String) { toast = ToastItem(message, kind: .info) }

    // MARK: What the shell shows

    /// AI Sessions shows the open questions in amber; with none, the running count. Projects shows its count,
    /// Machines "online/total". Nil (or nothing to count) hides the badge.
    func badge(for route: Route) -> NavBadge? {
        switch route {
        case .home: return nil
        case .sessions:
            if let asks = asks?.count, asks > 0 { return NavBadge(text: "\(asks)", needsYou: true) }
            if let running = running?.count, running > 0 { return NavBadge(text: "\(running)", needsYou: false) }
            return nil
        case .projects:
            guard let count = projects?.count, count > 0 else { return nil }
            return NavBadge(text: "\(count)", needsYou: false)
        case .machines:
            guard let online = machinesOnline, let total = machinesTotal, total > 0 else { return nil }
            return NavBadge(text: "\(online)/\(total)", needsYou: false)
        }
    }

    /// The thin live line under AI Sessions moves while any session runs.
    var isRunning: Bool { (running?.count ?? 0) > 0 }

    /// The screen title's second part.
    func subtitle(for route: Route, now: Date = .now) -> String {
        switch route {
        case .home: return Self.dayPart(now)
        case .sessions:
            guard let running = running?.count, let asks = asks?.count else { return "" }
            return asks > 0 ? "\(running) running · \(asks) need you" : "\(running) running"
        case .projects:
            guard let count = projects?.count else { return "" }
            return count == 1 ? "1 project" : "\(count) projects"
        case .machines:
            guard let online = machinesOnline, let total = machinesTotal else { return "" }
            return "\(online) of \(total) online"
        }
    }

    /// "Tuesday morning".
    static func dayPart(_ date: Date, calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: date)
        let part =
            switch hour {
            case 5..<12: "morning"
            case 12..<17: "afternoon"
            case 17..<22: "evening"
            default: "night"
            }
        let day = date.formatted(.dateTime.weekday(.wide))
        return "\(day) \(part)"
    }
}

#if DEBUG
extension ShellModel {
    /// Debug only (`-shellPreview`): made-up values so the shell can be screenshotted before the stores exist.
    func fillPreview() {
        asks = [
            ShellItem(id: "a1", title: "Edit src/routes/auth.ts", detail: "Harbor · claude · studio"),
            ShellItem(id: "a2", title: "Run npm install", detail: "Lumen · codex · linux-box"),
        ]
        running = [
            ShellItem(id: "s1", title: "Fix the login redirect", detail: "Harbor · claude"),
            ShellItem(id: "s2", title: "Add CSV export", detail: "Lumen · codex"),
            ShellItem(id: "s3", title: "Tidy the README", detail: "Atlas · claude"),
        ]
        projects = ["Harbor", "Lumen", "Atlas", "Beacon", "Quarry", "Sable"].map {
            ShellItem(id: $0.lowercased(), title: $0, detail: "example/\($0.lowercased())")
        }
        machinesOnline = 2
        machinesTotal = 3
        link = .connected
        coreAddress = "home-core.local:7420"
        coreVersion = "0.1.0"
    }
}
#endif
