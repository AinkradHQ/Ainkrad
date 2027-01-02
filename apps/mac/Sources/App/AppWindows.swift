import AppKit
import Foundation
import Observation

/// The models of Terminals' and AI Sessions' windows. The first window of each uses the app's own model; each window
/// New Window opens gets its own, made when it first shows and dropped once it closes, so it has its own open terminal
/// or session, list and Focus over the same Core records. An extra AI Sessions window also has its own Terminals model
/// for its side panel: one terminal screen can't be drawn in two windows.
@MainActor @Observable
final class AppWindows {
    @ObservationIgnored let terminals: TerminalsModel
    @ObservationIgnored let sessions: SessionsModel
    @ObservationIgnored private let shell: ShellModel
    @ObservationIgnored private let makeTerminals: (AppWindow) -> TerminalsModel
    @ObservationIgnored private let makeSessions: (AppWindow) -> SessionsModel
    @ObservationIgnored private var terminalCopies: [AppWindow: TerminalsModel] = [:]
    @ObservationIgnored private var sessionCopies: [AppWindow: (sessions: SessionsModel, panel: TerminalsModel)] = [:]
    @ObservationIgnored private var firstSessionsOpen = false

    init(
        shell: ShellModel, terminals: TerminalsModel, sessions: SessionsModel,
        makeTerminals: @escaping (AppWindow) -> TerminalsModel, makeSessions: @escaping (AppWindow) -> SessionsModel
    ) {
        self.shell = shell
        self.terminals = terminals
        self.sessions = sessions
        self.makeTerminals = makeTerminals
        self.makeSessions = makeSessions
        tie(sessions, to: terminals)
        follow()
    }

    func terminals(_ window: AppWindow) -> TerminalsModel {
        guard window.copy > 1 else { return terminals }
        if let model = terminalCopies[window] { return model }
        let model = quietWhenSeen(makeTerminals(window))
        model.shells = terminals.shells
        terminalCopies[window] = model
        return model
    }

    func sessions(_ window: AppWindow) -> SessionsModel { sessionCopy(window)?.sessions ?? sessions }

    /// The Terminals model an AI Sessions window's side panel draws with.
    func panelTerminals(_ window: AppWindow) -> TerminalsModel { sessionCopy(window)?.panel ?? terminals }

    private func sessionCopy(_ window: AppWindow) -> (sessions: SessionsModel, panel: TerminalsModel)? {
        guard window.copy > 1 else { return nil }
        if let copy = sessionCopies[window] { return copy }
        let model = makeSessions(window)
        let panel = quietWhenSeen(makeTerminals(window))
        panel.shells = terminals.shells
        tie(model, to: panel)
        panel.panelInFront = { [shell, weak model, weak panel] id in
            guard let model, let panel, NSApp.isActive, shell.takesKeys(window) else { return false }
            return model.panel == .terminal && panel.item(id)?.folder.sessionID == model.selection
        }
        panel.openInTerminals = { [weak self] id, inFocus in
            guard let self else { return }
            let terminals = frontTerminals
            terminals.open(id, fromList: false)
            if inFocus, !terminals.focus { terminals.setFocus(true) }
            shell.go(.terminals)
        }
        sessionCopies[window] = (model, panel)
        return (model, panel)
    }

    /// Closing a side panel ends its shells from here, whether or not anything of it is still on screen.
    private func tie(_ sessions: SessionsModel, to terminals: TerminalsModel) {
        sessions.panelToggled = { [weak terminals] open in
            if open { terminals?.panelClosed = false } else { terminals?.closePanel() }
        }
    }

    /// The model of the Terminals window `go` shows: the focused one, else the first open.
    var frontTerminals: TerminalsModel { terminals(shell.window(for: .terminals)) }
    /// The same for AI Sessions.
    var frontSessions: SessionsModel { sessions(shell.window(for: .sessions)) }

    /// Every Terminals model alive, side panels' included: Core's events and quitting reach each.
    var allTerminals: [TerminalsModel] { [terminals] + terminalCopies.values + sessionCopies.values.map(\.panel) }

    /// The terminal is on screen in the window in front, with Ainkrad active: its bell needs no notification, whichever
    /// window's model heard it.
    func inFrontShows(_ id: String) -> Bool {
        guard NSApp.isActive, let window = shell.strip.focused, window.app == .terminals, shell.takesKeys(window) else {
            return false
        }
        let model = terminals(window)
        return model.openID == id || model.splitID == id
    }

    /// A bell this model hears posts no notification while the window in front shows its terminal.
    func quietWhenSeen(_ model: TerminalsModel) -> TerminalsModel {
        let notify = model.notifyBell
        model.notifyBell = { [weak self] item in if self?.inFrontShows(item.id) != true { notify(item) } }
        return model
    }

    /// A window closed: its model goes, its screens let go first and what it queued goes on from the first window (a
    /// later window with its number starts empty).
    private func follow() {
        let open = withObservationTracking {
            shell.strip.openApps
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        for (window, model) in terminalCopies where !open.contains(window) { model.dropScreens() }
        // The first AI Sessions window closed: its side panel closes with it, as the others' do.
        let first = open.contains { $0.app == .sessions && $0.copy == 1 }
        if firstSessionsOpen, !first { sessions.panel = nil }
        firstSessionsOpen = first
        for (window, copy) in sessionCopies where !open.contains(window) {
            copy.panel.closePanel()
            copy.panel.dropScreens()
            sessions.takeQueue(from: copy.sessions)
        }
        terminalCopies = terminalCopies.filter { open.contains($0.key) }
        sessionCopies = sessionCopies.filter { open.contains($0.key) }
    }
}
