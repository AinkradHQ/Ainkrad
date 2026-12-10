import Foundation
import SwiftUI
import Testing

@testable import AinkradMac

@MainActor
struct SettingsNavigatorTests {
    private let scratch = Scratch()
    private func defaults() -> UserDefaults { scratch.defaults }

    @Test func startsOnAppearanceLook() {
        let navigator = SettingsNavigator(defaults: defaults())
        #expect(navigator.page == .appearance && navigator.tab == .look)
    }

    @Test func aPageWithTabsShowsItsFirstUntilOneIsPicked() {
        let navigator = SettingsNavigator(defaults: defaults())
        navigator.open(.appearance)
        #expect(navigator.tab == .look)
        navigator.select(.wallpaper)
        #expect(navigator.tab == .wallpaper)
    }

    @Test func aTabThePageDoesNotHaveIsIgnored() {
        let navigator = SettingsNavigator(defaults: defaults())
        navigator.open(.keyboard)
        navigator.select(.wallpaper)
        #expect(navigator.tab == nil && navigator.tab(of: .appearance) == .look)
    }

    @Test func thePageAndTabSurviveARelaunch() {
        let store = defaults()
        SettingsNavigator(defaults: store).open(.appearance, tab: .wallpaper)
        let again = SettingsNavigator(defaults: store)
        #expect(again.page == .appearance && again.tab == .wallpaper)
    }

    @Test func aStoredTabThePageLostFallsBackToItsFirst() {
        let store = defaults()
        store.set("appearance", forKey: "mac.settings.page")
        store.set("gone", forKey: "mac.settings.tab.appearance")
        #expect(SettingsNavigator(defaults: store).tab == .look)
    }

    @Test func everyGroupListsAPage() {
        for group in SettingsGroup.allCases { #expect(!SettingsPage.pages(in: group).isEmpty) }
    }
}
