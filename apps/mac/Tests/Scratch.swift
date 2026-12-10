import Foundation

/// A throwaway preference store and folder for one test, removed when the test lets go of it.
final class Scratch: @unchecked Sendable {
    // @unchecked: both are set once in init and only read after; the class exists so deinit can clean up.
    let name = "test.\(UUID().uuidString)"
    let defaults: UserDefaults
    let folder: URL

    init() {
        defaults = UserDefaults(suiteName: name)!
        folder = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }
}
