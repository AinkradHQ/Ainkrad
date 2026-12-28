import Foundation

/// How Settings open: over the screen (the default) or as a window on the strip.
enum SettingsPlace: String, Sendable {
    case overlay, window
    static let key = "mac.settings.place"
    init(_ defaults: UserDefaults) { self = defaults.string(forKey: Self.key).flatMap(Self.init) ?? .overlay }
}
