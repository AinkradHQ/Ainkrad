import Foundation
import Testing

/// Runs `body` against a throwaway UserDefaults suite, removed afterwards: no test touches `UserDefaults.standard`.
func withScratchDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let name = "ainkradui-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
}
