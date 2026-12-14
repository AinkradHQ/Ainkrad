import AppKit
import Combine
import SwiftUI

/// A key and its modifiers, as a person can type, store and see it. `key` is one character ("k", "]", "1") or the name
/// of a key without one ("left", "return", "f5").
struct KeyCombo: Hashable, Codable, Sendable {
    struct Modifiers: OptionSet, Hashable, Codable, Sendable {
        let rawValue: Int
        static let command = Modifiers(rawValue: 1)
        static let shift = Modifiers(rawValue: 2)
        static let option = Modifiers(rawValue: 4)
        static let control = Modifiers(rawValue: 8)
    }

    let key: String
    let modifiers: Modifiers

    init(_ key: String, _ modifiers: Modifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    /// The keys an event pressed, or nil for a key that can't be a shortcut.
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers: Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        let key: String
        if let name = Self.names.first(where: { $0.code == event.keyCode })?.name {
            key = name
        } else if let text = event.characters(byApplyingModifiers: []), let first = text.lowercased().first,
            !first.isWhitespace, first.unicodeScalars.allSatisfy({ $0.value < 0xF700 })
        {
            key = String(first)
        } else {
            return nil
        }
        self.init(key, modifiers)
    }

    /// Named keys by their key code: the same on every keyboard layout.
    private static let names: [(code: UInt16, name: String)] = [
        (123, "left"), (124, "right"), (126, "up"), (125, "down"), (36, "return"), (76, "return"), (48, "tab"),
        (49, "space"), (51, "delete"), (117, "forwardDelete"), (115, "home"), (119, "end"), (116, "pageUp"),
        (121, "pageDown"), (53, "escape"), (122, "f1"), (120, "f2"), (99, "f3"), (118, "f4"), (96, "f5"), (97, "f6"),
        (98, "f7"), (100, "f8"), (101, "f9"), (109, "f10"), (103, "f11"), (111, "f12"),
    ]

    /// For a menu item or a button.
    var shortcut: KeyboardShortcut {
        var m: EventModifiers = []
        if modifiers.contains(.command) { m.insert(.command) }
        if modifiers.contains(.shift) { m.insert(.shift) }
        if modifiers.contains(.option) { m.insert(.option) }
        if modifiers.contains(.control) { m.insert(.control) }
        return KeyboardShortcut(equivalent, modifiers: m)
    }

    private var equivalent: KeyEquivalent {
        switch key {
        case "left": .leftArrow
        case "right": .rightArrow
        case "up": .upArrow
        case "down": .downArrow
        case "return": .return
        case "tab": .tab
        case "space": .space
        case "delete": .delete
        case "forwardDelete": .deleteForward
        case "home": .home
        case "end": .end
        case "pageUp": .pageUp
        case "pageDown": .pageDown
        case "escape": .escape
        default:
            if key.count > 1, key.hasPrefix("f"), let n = Int(key.dropFirst()), (1...12).contains(n),
                let scalar = UnicodeScalar(0xF704 + n - 1)
            {
                KeyEquivalent(Character(scalar))
            } else {
                KeyEquivalent(key.first ?? " ")
            }
        }
    }

    /// As the Mac writes it: modifiers in ⌃⌥⇧⌘ order, then the key ("⇧⌘]").
    var display: String {
        let marks: [(Modifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let names = [
            "left": "←", "right": "→", "up": "↑", "down": "↓", "return": "↩", "tab": "⇥", "space": "Space",
            "delete": "⌫", "forwardDelete": "⌦", "home": "↖", "end": "↘", "pageUp": "⇞", "pageDown": "⇟", "escape": "⎋",
        ]
        let name = names[key] ?? key.uppercased()
        return marks.filter { modifiers.contains($0.0) }.map(\.1).joined() + name
    }

    /// A function key needs nothing else; any other key needs ⌘, ⌃ or ⌥, so typing never fires a shortcut.
    var isUsable: Bool {
        (key.count > 1 && key.hasPrefix("f") && Int(key.dropFirst()) != nil)
            || !modifiers.isDisjoint(with: [.command, .control, .option])
    }

    /// Keys that move or delete in text: a menu shortcut on them would take them from every text field.
    var editsText: Bool {
        ["left", "right", "up", "down", "delete", "forwardDelete", "home", "end", "pageUp", "pageDown"].contains(key)
    }

    /// Keys macOS or text editing already own; a shortcut there would never fire, or would take them away.
    static let reserved: [KeyCombo: String] = [
        KeyCombo("q"): "Quit", KeyCombo("h"): "Hide", KeyCombo("h", [.command, .option]): "Hide Others",
        KeyCombo("m"): "Minimize", KeyCombo("tab"): "the app switcher", KeyCombo("space"): "Spotlight",
        KeyCombo("`"): "the window switcher", KeyCombo("c"): "Copy", KeyCombo("v"): "Paste", KeyCombo("x"): "Cut",
        KeyCombo("z"): "Undo", KeyCombo("z", [.command, .shift]): "Redo", KeyCombo("a"): "Select All",
    ]
}

/// The shortcuts, with the person's changes: kept across launches, one per command, never two commands on the same
/// keys. An `ObservableObject`, so the menu bar (which does not follow `@Observable`) rebuilds when one changes.
@MainActor
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()

    /// The person's changes; a command missing here has its default. A nil value is a removed shortcut.
    @Published private var custom: [String: KeyCombo?]
    /// The Keyboard page is waiting for keys: no shortcut acts until it has them.
    @Published var recording = false
    private let defaults: UserDefaults
    private static let key = "mac.shortcuts"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved =
            defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: KeyCombo?].self, from: $0) }
            ?? [:]
        // Only commands that still exist; a saved change that now clashes with another command's keys (a new default)
        // goes back to its own default.
        custom = saved.filter { ShellShortcut(rawValue: $0.key) != nil }
        for command in ShellShortcut.allCases {
            guard case .some(.some(let keys)) = custom[command.rawValue] else { continue }
            if ShellShortcut.allCases.contains(where: { $0 != command && combo($0) == keys }) {
                custom[command.rawValue] = nil
            }
        }
    }

    func combo(_ command: ShellShortcut) -> KeyCombo? {
        if let entry = custom[command.rawValue] { return entry }
        return command.defaultCombo
    }

    func isChanged(_ command: ShellShortcut) -> Bool { custom[command.rawValue] != nil }
    var anyChanged: Bool { !custom.isEmpty }

    /// The command these keys run, if any.
    func command(for combo: KeyCombo) -> ShellShortcut? { ShellShortcut.allCases.first { self.combo($0) == combo } }

    enum Refusal: Equatable {
        case needsModifier
        case reserved(String)
        case taken(ShellShortcut)
        case editsText

        var message: String {
            switch self {
            case .needsModifier: "Add ⌘, ⌃ or ⌥, so typing never runs it."
            case .editsText: "Text fields use those keys. Pick others."
            case .reserved(let owner): "That's \(owner), which macOS keeps."
            case .taken(let other): "Already used by “\(other.title)”."
            }
        }
    }

    /// Gives `command` new keys, or none (nil). Refused, nothing changes.
    @discardableResult func set(_ combo: KeyCombo?, for command: ShellShortcut) -> Refusal? {
        if let combo {
            guard combo.isUsable else { return .needsModifier }
            if let owner = KeyCombo.reserved[combo] { return .reserved(owner) }
            // Only the commands that act outside text fields may take keys that edit text (see `ShellKeys`).
            if combo.editsText, !command.outsideText { return .editsText }
            if let other = self.command(for: combo), other != command { return .taken(other) }
        }
        if combo == command.defaultCombo {
            custom[command.rawValue] = nil
        } else {
            custom[command.rawValue] = .some(combo)
        }
        save()
        return nil
    }

    /// Back to its default keys, unless another command has taken them since.
    @discardableResult func reset(_ command: ShellShortcut) -> Refusal? { set(command.defaultCombo, for: command) }

    func resetAll() {
        custom = [:]
        save()
    }

    /// The person's changes, to put back with `restore` (Undo of Reset Shortcuts).
    var changes: [String: KeyCombo?] { custom }

    func restore(_ changes: [String: KeyCombo?]) {
        custom = changes.filter { ShellShortcut(rawValue: $0.key) != nil }
        save()
    }

    private func save() {
        if custom.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(custom) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
