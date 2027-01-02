import Combine
import Observation
import SwiftUI

/// What the menu bar shows (greyed out while locked; each app's items and titles), mirrored from the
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
        var session: SessionMenuState
        var project: ProjectMenuState
        var decisions: DecisionsMenuState
        var brain: BrainMenuState
        /// Decisions is in front on its Models side: ⌘N adds a model there.
        var addsModel: Bool
        /// The person is away: the item that says so offers the way back.
        var away: Bool
    }

    @Published private(set) var state: State
    /// The session menu's costly part, followed apart (`followDetail`).
    @Published private(set) var sessionDetail: SessionMenuDetail
    private let read: @MainActor () -> State
    private let readDetail: @MainActor () -> SessionMenuDetail
    /// Which read of the detail is the watched one: a change seen by an older read is ignored.
    private var detailRead = 0

    init(
        _ read: @escaping @MainActor () -> State, detail readDetail: @escaping @MainActor () -> SessionMenuDetail
    ) {
        self.read = read
        self.readDetail = readDetail
        state = read()
        sessionDetail = readDetail()
        follow()
        followDetail()
    }

    /// Reads the state while Observation watches what it touched; any change reads it again and publishes only a
    /// different state.
    private func follow() {
        let new = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        // Another session, or another state of it: its menu must not wait.
        let moved = new.session != state.session
        if new != state { state = new }
        if moved { followDetail() }
    }

    private func followDetail() {
        detailRead += 1
        let mine = detailRead
        let new = withObservationTracking {
            readDetail()
        } onChange: { [weak self] in
            Task { @MainActor in await self?.followDetailSoon(mine) }
        }
        if new != sessionDetail { sessionDetail = new }
    }

    /// A streaming conversation changes every 50 ms: its changes are read together, half a second on. Nothing runs
    /// while nothing changes.
    private func followDetailSoon(_ from: Int) async {
        try? await Task.sleep(for: .milliseconds(500))
        if from == detailRead { followDetail() }
    }
}

extension MenuMirror {
    /// The menu bar's state from the shell and the apps that add menus.
    convenience init(
        shell: ShellModel, windows: AppWindows, hosts: HostsModel, lore: LoreModel, decisions: DecisionsModel,
        projects: ProjectsModel, brain: BrainModel
    ) {
        let read: @MainActor () -> State = {
            let terminals = windows.frontTerminals
            return State(
                locked: shell.locked,
                terminal: TerminalMenuState(terminals, open: shell.takesKeys(.terminals) && terminals.openID != nil),
                host: HostMenuState(hosts, inFront: shell.takesKeys(.hosts)),
                lore: LoreMenuState(
                    lore, inFront: shell.takesKeys(.lore), canOpen: !shell.locked && !shell.modalOpen),
                session: SessionMenuState(windows.frontSessions, inFront: shell.takesKeys(.sessions)),
                project: ProjectMenuState(projects, inFront: shell.takesKeys(.projects)),
                decisions: DecisionsMenuState(
                    decisions, inFront: shell.takesKeys(.decisions), usable: !shell.locked && !shell.modalOpen),
                brain: BrainMenuState(brain, inFront: shell.takesKeys(.brain)),
                addsModel: shell.takesKeys(.decisions) && decisions.side == .models,
                away: decisions.autonomy?.away == true)
        }
        self.init(read) {
            SessionMenuDetail(windows.frontSessions, inFront: shell.takesKeys(.sessions))
        }
    }
}
