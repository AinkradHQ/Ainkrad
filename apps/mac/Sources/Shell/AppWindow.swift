import SwiftUI

/// One window on the strip: an app, and which of its windows it is. Terminals and AI Sessions can have more than one
/// (New Window, ⇧⌘N), each with its own open terminal or session; every other app has one, `copy` 1.
struct AppWindow: Hashable, Sendable {
    let app: Route
    let copy: Int

    init(_ app: Route, copy: Int = 1) {
        self.app = app
        self.copy = copy
    }

    /// Its name in the debug bridge (`closeapp:`): the app, then `~2`, `~3` for its second and third windows.
    var rawValue: String { copy == 1 ? app.rawValue : "\(app.rawValue)~\(copy)" }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: "~", maxSplits: 1).map(String.init)
        guard let app = parts.first.flatMap(Route.init(rawValue:)) else { return nil }
        let copy = parts.count == 2 ? Int(parts[1]) : 1
        guard let copy, copy == 1 || (copy > 1 && app.hasWindows) else { return nil }
        self.init(app, copy: copy)
    }

    /// Its tab's name: the app's, numbered from its second window.
    var title: String { copy == 1 ? app.title : "\(app.title) \(copy)" }
}

extension Route {
    /// New Window opens another window of it: Terminals and AI Sessions.
    var hasWindows: Bool { self == .terminals || self == .sessions }
}

extension EnvironmentValues {
    /// The strip window a view is drawn in, so its keys act only while that window is the focused one.
    @Entry var appWindow = AppWindow(.home)
}
