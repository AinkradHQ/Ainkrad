import Foundation
import Testing

@testable import AinkradMac

@MainActor
struct ShellShortcutTests {
    @Test func noTwoCommandsShareAShortcut() {
        let all = ShellShortcut.allCases.compactMap(\.defaultCombo)
        #expect(Set(all).count == all.count)
    }

    @Test func everyCommandHasAShortcut() {
        #expect(ShellShortcut.allCases.allSatisfy { $0.defaultCombo?.isUsable == true })
        #expect(ShellShortcut.allCases.allSatisfy { $0.defaultCombo.flatMap { KeyCombo.reserved[$0] } == nil })
    }

    @Test func shortcutsReadAsTheMacWritesThem() {
        #expect(ShellShortcut.nextScreen.defaultCombo?.display == "⇧⌘]")
        #expect(ShellShortcut.newSessionAdvanced.defaultCombo?.display == "⌥⌘N")
        #expect(ShellShortcut.stackWindow.defaultCombo?.display == "⌥⌘↓")
        #expect(Route.projects.command.defaultCombo?.display == "⇧⌘P" && Route.settings.command == .settings)
    }

    @Test func aChangedShortcutIsKeptAndCanGoBack() {
        let scratch = Scratch()
        let store = ShortcutStore(defaults: scratch.defaults)
        #expect(store.set(KeyCombo("j"), for: .goTo) == nil)
        #expect(ShortcutStore(defaults: scratch.defaults).combo(.goTo) == KeyCombo("j"))
        #expect(store.isChanged(.goTo) && store.command(for: KeyCombo("j")) == .goTo)
        store.reset(.goTo)
        #expect(store.combo(.goTo) == KeyCombo("k") && !store.anyChanged)
    }

    @Test func aShortcutCanBeRemoved() {
        let store = ShortcutStore(defaults: Scratch().defaults)
        store.set(nil, for: .overview)
        #expect(store.combo(.overview) == nil && store.command(for: KeyCombo("o")) == nil)
    }

    @Test func keysInUseOrWithoutAModifierAreRefused() {
        let store = ShortcutStore(defaults: Scratch().defaults)
        #expect(store.set(KeyCombo("k"), for: .overview) == .taken(.goTo))
        #expect(store.set(KeyCombo("q"), for: .overview) == .reserved("Quit"))
        #expect(store.set(KeyCombo("j", [.shift]), for: .overview) == .needsModifier)
        #expect(store.set(KeyCombo("f5", []), for: .overview) == nil)
        #expect(store.combo(.overview) == KeyCombo("f5", []))
    }

    @Test func onlyCommandsOutsideTextMayTakeTextEditingKeys() {
        let store = ShortcutStore(defaults: Scratch().defaults)
        #expect(store.set(KeyCombo("left", [.command, .shift]), for: .goTo) == .editsText)
        #expect(store.set(KeyCombo("left", [.command, .shift]), for: .nextWindow) == nil)
    }

    @Test func savedShortcutsForGoneCommandsOrClashingKeysAreDropped() throws {
        let scratch = Scratch()
        let saved: [String: KeyCombo?] = ["gone": KeyCombo("j"), "overview": KeyCombo("k")]
        scratch.defaults.set(try JSONEncoder().encode(saved), forKey: "mac.shortcuts")
        let store = ShortcutStore(defaults: scratch.defaults)
        #expect(!store.anyChanged && store.combo(.overview) == ShellShortcut.overview.defaultCombo)
    }

    @Test func goingBackIsRefusedWhenAnotherCommandTookTheKeys() {
        let store = ShortcutStore(defaults: Scratch().defaults)
        store.set(nil, for: .goTo)
        store.set(KeyCombo("k"), for: .overview)
        #expect(store.reset(.goTo) == .taken(.overview))
        store.resetAll()
        #expect(store.combo(.goTo) == KeyCombo("k") && store.combo(.overview) == KeyCombo("o"))
    }
}
