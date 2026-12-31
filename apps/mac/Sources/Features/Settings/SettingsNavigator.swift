import Foundation
import Observation

/// The headings Settings' pages sit under, in list order.
enum SettingsGroup: CaseIterable, Sendable {
    case general, apps, accounts, advanced

    var title: String {
        switch self {
        case .general: "General"
        case .apps: "Apps"
        case .accounts: "Accounts"
        case .advanced: "Advanced"
        }
    }
}

/// A tab inside a Settings page.
enum SettingsTab: String, Sendable {
    case thisMac, notifications, updates, look, wallpaper

    var title: String { self == .thisMac ? "This Mac" : rawValue.capitalized }
}

/// One Settings page: where it is listed, what it is called, and its tabs (none for most).
enum SettingsPage: String, CaseIterable, Sendable {
    case general, appearance, keyboard, lock, sessions, projects, machines, terminals, hosts, lore, brain, decisions
    case logins, advanced

    var group: SettingsGroup {
        switch self {
        case .general, .appearance, .keyboard, .lock: .general
        case .sessions, .projects, .machines, .terminals, .hosts, .lore, .brain, .decisions: .apps
        case .logins: .accounts
        case .advanced: .advanced
        }
    }

    var title: String { self == .sessions ? "AI Sessions" : rawValue.capitalized }

    /// The line under the page's title.
    var subtitle: String {
        switch self {
        case .general: "This Core, startup, notifications and updates"
        case .appearance: "Night, day, accent, wallpaper and the window"
        case .keyboard: "Every shortcut, in one place"
        case .lock: "Touch ID before Ainkrad shows anything"
        case .sessions: "How new AI Sessions start and look"
        case .projects: "Defaults for new projects, pull requests and branches"
        case .machines: "Slots, alerts and this Mac"
        case .terminals: "Theme, text, cursor, opening and ending"
        case .hosts: "Where ssh runs, and checking hosts"
        case .lore: "Notes, the Today note and the editor"
        case .brain: "The model that words what Ainkrad proposes to remember"
        case .decisions: "The day’s limits for decision models, and what Away answers"
        case .logins: "One login for every machine"
        case .advanced: "The command line, logs and resets"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "circle.lefthalf.filled"
        case .keyboard: "keyboard"
        case .lock: "lock"
        case .sessions: Route.sessions.symbol
        case .projects: Route.projects.symbol
        case .machines: Route.machines.symbol
        case .terminals: Route.terminals.symbol
        case .hosts: Route.hosts.symbol
        case .lore: Route.lore.symbol
        case .brain: Route.brain.symbol
        case .decisions: Route.decisions.symbol
        case .logins: "key"
        case .advanced: "slider.horizontal.3"
        }
    }

    var tabs: [SettingsTab] {
        switch self {
        case .general: [.thisMac, .notifications, .updates]
        case .appearance: [.look, .wallpaper]
        default: []
        }
    }

    static func pages(in group: SettingsGroup) -> [SettingsPage] { allCases.filter { $0.group == group } }
}

/// Which Settings page shows, and which tab of each page. Kept across launches, so Settings reopen where they were
/// left; any part of the shell can open a page directly (`open(_:tab:)`).
@MainActor @Observable
final class SettingsNavigator {
    private(set) var page: SettingsPage
    /// A card to scroll to (`settingsCard`), for the debug walk; cleared once scrolled.
    var scrollTarget: String?
    private var chosenTabs: [SettingsPage: SettingsTab]
    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let page = "mac.settings.page"
        static func tab(_ page: SettingsPage) -> String { "mac.settings.tab.\(page.rawValue)" }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        page = defaults.string(forKey: Key.page).flatMap(SettingsPage.init) ?? .general
        chosenTabs = [:]
        for page in SettingsPage.allCases {
            // A stored tab the page no longer has is ignored, so the page falls back to its first.
            if let tab = defaults.string(forKey: Key.tab(page)).flatMap(SettingsTab.init), page.tabs.contains(tab) {
                chosenTabs[page] = tab
            }
        }
    }

    /// The tab on screen: the one chosen on this page, else its first; nil for a page without tabs.
    var tab: SettingsTab? { tab(of: page) }

    func tab(of page: SettingsPage) -> SettingsTab? { chosenTabs[page] ?? page.tabs.first }

    /// Shows a page, and one of its tabs when given.
    func open(_ page: SettingsPage, tab: SettingsTab? = nil) {
        self.page = page
        defaults.set(page.rawValue, forKey: Key.page)
        if let tab { select(tab) }
    }

    /// Picks a tab of the page on screen. A tab the page does not have is ignored.
    func select(_ tab: SettingsTab) {
        guard page.tabs.contains(tab) else { return }
        chosenTabs[page] = tab
        defaults.set(tab.rawValue, forKey: Key.tab(page))
    }
}
