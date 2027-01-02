import Combine
import Observation
import SwiftUI

/// What the menu bar shows (greyed out while locked; Lore's, Hosts' and the open terminal's titles), mirrored from the
/// models and published only when it changes. The app observes this, not the models: reading them in the app's body
/// updated the whole window's root on every route change (17 % of the main thread while switching apps), and reading
/// them in `ShellCommands` alone left the menus as they were (checked through the debug channel's `menus:`).
@MainActor
final class MenuMirror: ObservableObject {
    struct State: Equatable {
        var locked: Bool
        var terminal: TerminalMenuState
        var host: HostMenuState
        var lore: LoreMenuState
        /// Decisions is in front on its Models side: ⌘N adds a model there.
        var addsModel: Bool
        /// The person is away: the item that says so offers the way back.
        var away: Bool
    }

    @Published private(set) var state: State
    private let read: @MainActor () -> State

    init(_ read: @escaping @MainActor () -> State) {
        self.read = read
        state = read()
        follow()
    }

    /// Reads the state while Observation watches what it touched; any change reads it again and publishes only a
    /// different state.
    private func follow() {
        let new = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        if new != state { state = new }
    }
}

extension MenuMirror {
    /// The menu bar's state from the shell and the apps that add menus.
    convenience init(
        shell: ShellModel, windows: AppWindows, hosts: HostsModel, lore: LoreModel, decisions: DecisionsModel
    ) {
        self.init {
            let terminals = windows.frontTerminals
            return State(
                locked: shell.locked,
                terminal: TerminalMenuState(terminals, open: shell.takesKeys(.terminals) && terminals.openID != nil),
                host: HostMenuState(hosts, inFront: shell.takesKeys(.hosts)),
                lore: LoreMenuState(
                    lore, inFront: shell.takesKeys(.lore), canOpen: !shell.locked && !shell.modalOpen),
                addsModel: shell.takesKeys(.decisions) && decisions.side == .models,
                away: decisions.autonomy?.away == true)
        }
    }
}
