@testable import AinkradMac

/// Each app's first window by its app's name, so tests read `strip.open(.sessions)` as they did before New Window.
extension AppWindow {
    static let home = AppWindow(.home)
    static let sessions = AppWindow(.sessions)
    static let projects = AppWindow(.projects)
    static let machines = AppWindow(.machines)
    static let terminals = AppWindow(.terminals)
    static let hosts = AppWindow(.hosts)
    static let lore = AppWindow(.lore)
    static let decisions = AppWindow(.decisions)
    static let brain = AppWindow(.brain)
    static let settings = AppWindow(.settings)
}

extension AppWindows {
    /// The windows of a test: `terminals` is the first Terminals window's model; New Window's get fresh ones.
    static func over(_ shell: ShellModel, _ terminals: TerminalsModel) -> AppWindows {
        let (stores, defaults) = (terminals.stores, terminals.defaults)
        return AppWindows(
            shell: shell, terminals: terminals,
            sessions: SessionsModel(stores: stores, defaults: defaults, remembers: false) { nil },
            makeTerminals: { _ in TerminalsModel(stores: stores, defaults: defaults) { nil } },
            makeSessions: { _ in SessionsModel(stores: stores, defaults: defaults, remembers: false) { nil } })
    }
}
