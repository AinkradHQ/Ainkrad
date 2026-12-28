import Foundation
import Observation

/// The models of Terminals' and AI Sessions' windows. The first window of each uses the app's own model; each window
/// New Window opens gets its own, made when it first shows and dropped once it closes, so it has its own open terminal
/// or session, list and Focus over the same Core records.
@MainActor @Observable
final class AppWindows {
    @ObservationIgnored let terminals: TerminalsModel
    @ObservationIgnored let sessions: SessionsModel
    @ObservationIgnored private let shell: ShellModel
    @ObservationIgnored private let makeTerminals: (AppWindow) -> TerminalsModel
    @ObservationIgnored private let makeSessions: (AppWindow) -> SessionsModel
    @ObservationIgnored private var terminalCopies: [AppWindow: TerminalsModel] = [:]
    @ObservationIgnored private var sessionCopies: [AppWindow: SessionsModel] = [:]

    init(
        shell: ShellModel, terminals: TerminalsModel, sessions: SessionsModel,
        makeTerminals: @escaping (AppWindow) -> TerminalsModel, makeSessions: @escaping (AppWindow) -> SessionsModel
    ) {
        self.shell = shell
        self.terminals = terminals
        self.sessions = sessions
        self.makeTerminals = makeTerminals
        self.makeSessions = makeSessions
        follow()
    }

    func terminals(_ window: AppWindow) -> TerminalsModel {
        guard window.copy > 1 else { return terminals }
        if let model = terminalCopies[window] { return model }
        let model = makeTerminals(window)
        terminalCopies[window] = model
        return model
    }

    func sessions(_ window: AppWindow) -> SessionsModel {
        guard window.copy > 1 else { return sessions }
        if let model = sessionCopies[window] { return model }
        let model = makeSessions(window)
        sessionCopies[window] = model
        return model
    }

    /// The model of the Terminals window `go` shows: the focused one, else the first open.
    var frontTerminals: TerminalsModel { terminals(shell.window(for: .terminals)) }
    /// The same for AI Sessions.
    var frontSessions: SessionsModel { sessions(shell.window(for: .sessions)) }

    /// Every Terminals model alive: Core's events and quitting reach each.
    var allTerminals: [TerminalsModel] { [terminals] + terminalCopies.values }

    /// A window closed: its model goes, its screens let go first (a later window with its number starts empty).
    private func follow() {
        let open = withObservationTracking {
            shell.strip.openApps
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        for (window, model) in terminalCopies where !open.contains(window) { model.dropScreens() }
        terminalCopies = terminalCopies.filter { open.contains($0.key) }
        sessionCopies = sessionCopies.filter { open.contains($0.key) }
    }
}
