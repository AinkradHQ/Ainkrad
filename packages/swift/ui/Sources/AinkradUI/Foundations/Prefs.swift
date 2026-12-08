import Foundation

/// A setting's value as UserDefaults keeps it.
protocol PrefsValue {
    init?(stored: Any)
    var stored: Any { get }
}

extension Double: PrefsValue {
    /// A launch argument (`-core.textScale 1.5`) arrives as text.
    init?(stored: Any) {
        guard let v = stored as? Double ?? (stored as? String).flatMap(Double.init) else { return nil }
        self = v
    }
    var stored: Any { self }
}

extension PrefsValue where Self: RawRepresentable, RawValue == String {
    init?(stored: Any) {
        guard let raw = stored as? String else { return nil }
        self.init(rawValue: raw)
    }
    var stored: Any { rawValue }
}

extension CoreAccent: PrefsValue {}
extension SurfaceMode: PrefsValue {}
extension CoreWallpaper: PrefsValue {}

/// The UserDefaults behind the settings classes: each reads its values once, then writes one key when one value changes
/// (from its `didSet`; `@Observable` takes no property wrappers).
struct PrefsStore {
    let defaults: UserDefaults
    init(_ defaults: UserDefaults) { self.defaults = defaults }

    func get<V: PrefsValue>(_ key: String, or fallback: V) -> V {
        defaults.object(forKey: key).flatMap(V.init(stored:)) ?? fallback
    }

    func set(_ value: some PrefsValue, _ key: String) { defaults.set(value.stored, forKey: key) }
}
