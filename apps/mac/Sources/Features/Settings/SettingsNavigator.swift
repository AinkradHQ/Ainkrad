import Foundation
import Observation

/// The headings Settings' pages sit under, in list order.
enum SettingsGroup: CaseIterable, Sendable {
    case general

    var title: String {
        switch self {
        case .general: "General"
        }
    }
}

/// A tab inside a Settings page.
enum SettingsTab: String, Sendable {
    case look, wallpaper

    var title: String { rawValue.capitalized }
}

/// One Settings page: where it is listed, what it is called, and its tabs (none for most).
enum SettingsPage: String, CaseIterable, Sendable {
    case appearance, keyboard, lock

    var group: SettingsGroup {
        switch self {
        case .appearance, .keyboard, .lock: .general
        }
    }

    var title: String { rawValue.capitalized }

    /// The line under the page's title.
    var subtitle: String {
        switch self {
        case .appearance: "Night, day, accent, wallpaper and the window"
        case .keyboard: "Every shortcut, in one place"
        case .lock: "Touch ID before Ainkrad shows anything"
        }
    }

    var symbol: String {
        switch self {
        case .appearance: "circle.lefthalf.filled"
        case .keyboard: "keyboard"
        case .lock: "lock"
        }
    }

    var tabs: [SettingsTab] {
        switch self {
        case .appearance: [.look, .wallpaper]
        case .keyboard, .lock: []
        }
    }

    static func pages(in group: SettingsGroup) -> [SettingsPage] { allCases.filter { $0.group == group } }
}

/// Which Settings page shows, and which tab of each page. Kept across launches, so Settings reopen where they were
/// left; any part of the shell can open a page directly (`open(_:tab:)`).
@MainActor @Observable
final class SettingsNavigator {
    private(set) var page: SettingsPage
    private var chosenTabs: [SettingsPage: SettingsTab]
    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let page = "mac.settings.page"
        static func tab(_ page: SettingsPage) -> String { "mac.settings.tab.\(page.rawValue)" }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        page = defaults.string(forKey: Key.page).flatMap(SettingsPage.init) ?? .appearance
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
