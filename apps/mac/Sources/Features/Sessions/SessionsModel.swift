import AinkradKit
import AinkradUI
import Foundation
import Observation
import SwiftUI

/// What the AI Sessions window shows: the open session, the search, the project filter and which groups are folded.
/// The records come from the shared `CoreStores`; this holds only the person's choices.
@MainActor @Observable
final class SessionsModel {
    let stores: CoreStores
    /// The paired Core, or nil before pairing.
    private let connection: @MainActor () -> CoreConnection?

    /// The open session's id, or nil for none. Kept across launches.
    var selection: String? {
        didSet { UserDefaults.standard.set(selection, forKey: Self.selectionKey) }
    }
    var query = ""
    /// Only this project's sessions; nil for all.
    var projectFilter: String?
    /// Groups folded by their heading, kept across launches.
    var folded: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "sessions.folded") ?? []) {
        didSet { UserDefaults.standard.set(Array(folded), forKey: "sessions.folded") }
    }
    /// Projects whose "Earlier" sessions are shown.
    var showsEarlier: Set<String> = []
    /// The list is hidden, so the conversation takes the whole window (⌃⌘S).
    var sidebarHidden = false

    /// The next AI Session, while it is being written on the start screen.
    var draft = SessionDraft()
    /// What is being written to each session, so switching away keeps it.
    private var replies: [String: String] = [:]
    /// What is being written to the open session.
    var reply: String {
        get { selection.flatMap { replies[$0] } ?? "" }
        set { if let selection { replies[selection] = newValue } }
    }
    /// Messages Core accepted that the agent hasn't picked up yet: shown at once, until its own copy arrives.
    private(set) var pending: [String: [PendingMessage]] = [:]
    /// The side panel's open tab, or nil when it is closed.
    var panel: SidePanel? {
        didSet { if let panel { lastPanel = panel } }
    }
    /// Each session's changes against its base, as the machine last reported them.
    private(set) var changes: [String: Changes] = [:]
    /// A start or a send is on its way to Core.
    private(set) var sending = false
    /// Why the last start or send failed, shown over the box until the next try.
    var problem: String?
    /// Bumped to put the cursor in the box (New AI Session ⌘N, ⌘L).
    private(set) var focusRequest = 0

    /// Puts the cursor in the open box (⌘L).
    func focusBox() { focusRequest += 1 }
    /// The shell's last New AI Session request this window answered.
    private var answeredNewSession = 0

    init(stores: CoreStores, connection: @escaping @MainActor () -> CoreConnection?) {
        self.stores = stores
        self.connection = connection
        selection = UserDefaults.standard.string(forKey: Self.selectionKey)
    }

    private static let selectionKey = "sessions.selection"

    // MARK: Starting and writing

    /// Shows the start screen with the cursor in its box: New AI Session.
    func startNew() {
        selection = nil
        problem = nil
        sidebarHidden = false
        focusRequest += 1
    }

    /// Answers the shell's New AI Session (⌘N, the launcher, the button) once per request.
    func answerNewSession(_ request: Int) {
        guard request != answeredNewSession else { return }
        answeredNewSession = request
        startNew()
    }

    /// Starts the draft as a new AI Session, then opens it.
    func start() async {
        guard let project = draft.project(in: stores) else {
            problem = "Add a project first: an AI Session works in one."
            return
        }
        let runner = draft.runner(in: stores)?.id
        guard let agent = draft.agent(in: stores) else {
            problem = "That machine has no agent ready. Set one up on it, or pick another machine."
            return
        }
        let mode = draft.mode.rawValue
        let prompt = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        await send { core throws(CoreError) in
            let session = try await core.call {
                try await $0.createSession(
                    body: .json(
                        .init(
                            projectId: project.id, agent: agent, prompt: prompt, runnerId: runner, branch: nil,
                            mode: mode))
                ).created.body.json
            }
            self.stores.sessions.upsert(session)
            self.noteSent(prompt, to: session.id)
            self.selection = session.id
            self.draft.text = ""
        }
    }

    /// Sends what is written to the open session. Its answer arrives as updates.
    func sendReply() async {
        guard let id = selection else { return }
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.promptSession(path: .init(id: id), body: .json(.init(text: text, attachments: nil)))
                    .accepted
            }
            self.replies[id] = ""
            self.noteSent(text, to: id)
        }
    }

    /// Shows a message Core accepted right away, until the agent's own copy reaches the thread.
    func noteSent(_ text: String, to id: String) {
        pending[id, default: []].append(PendingMessage(text: text))
    }

    /// The messages still waiting: those the thread doesn't show yet.
    func waiting(_ id: String) -> [PendingMessage] {
        guard let queued = pending[id], !queued.isEmpty else { return [] }
        var sent = (stores.histories[id]?.items ?? []).suffix(40).compactMap { item -> String? in
            if case .user(let text) = item.content { text } else { nil }
        }
        return queued.filter { message in
            guard let index = sent.firstIndex(of: message.text) else { return true }
            sent.remove(at: index)
            return false
        }
    }

    /// Switches the open session's mode (an id the agent offered).
    func setMode(_ mode: String) async {
        guard let id = selection else { return }
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.setSessionMode(path: .init(id: id), body: .json(.init(mode: mode))).accepted
            }
        }
    }

    /// Changes one of the open session's agent settings, like its model; the agent reports the result.
    func setConfig(_ option: String, to value: String) async {
        guard let id = selection else { return }
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.setSessionConfig(path: .init(id: id), body: .json(.init(id: option, value: value)))
                    .accepted
            }
        }
    }

    /// Ends the open session and frees its agent; its history stays.
    func end(_ id: String) async {
        await send { core throws(CoreError) in
            _ = try await core.call { try await $0.endSession(path: .init(id: id)).accepted }
        }
    }

    func changesFor(_ id: String) -> Changes? { changes[id] }

    /// Opens the side panel on a tab.
    func open(_ tab: SidePanel) {
        withAnimation(Motion.out(Motion.move)) { panel = tab }
    }

    /// Shows the side panel on its last tab, or hides it (⌥⌘P).
    func togglePanel() {
        withAnimation(Motion.out(Motion.move)) { panel = panel == nil ? lastPanel : nil }
    }

    /// The tab the panel opens on next.
    private var lastPanel: SidePanel {
        get { SidePanel(rawValue: UserDefaults.standard.string(forKey: "sessions.panel") ?? "") ?? .changes }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "sessions.panel") }
    }

    /// Asks the session's machine for its changes against the base branch.
    func loadChanges(_ id: String) async {
        guard let connection = connection() else { return }
        do {
            let files = try await connection.call { core in
                try await core.getSessionDiff(path: .init(id: id)).ok.body.json.files
            }
            changes[id] = .loaded(
                files.map { Changes.File(path: $0.path, status: $0.status.rawValue, patch: $0.patch) })
        } catch {
            changes[id] = .failed(error.line)
        }
    }

    /// Loads a session's conversation the first time it opens; live updates keep it current after that.
    func openHistory(_ id: String) async {
        guard let connection = connection() else { return }
        do {
            try await stores.histories.open(id, using: connection)
        } catch {
            problem = error.line
        }
    }

    /// Answers what the open session asks; the thread and the list follow from Core's updates.
    func answer(_ askID: String, option: String) async {
        guard let id = selection else { return }
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.answerSession(path: .init(id: id), body: .json(.init(askId: askID, optionId: option)))
                    .accepted
            }
        }
    }

    /// Sends the open session's last message again, after it failed.
    func retry() async {
        guard let id = selection else { return }
        let last = (stores.histories[id]?.items ?? []).reversed().lazy.compactMap { item -> String? in
            if case .user(let text) = item.content { text } else { nil }
        }.first
        guard let last else { return }
        reply = last
        await sendReply()
    }

    /// Answers a session's open question from outside its window (the bell): allow once, or reject once. Returns why
    /// it failed, if it did.
    func answerFromBell(_ id: String, allow: Bool) async -> String? {
        guard let ask = stores.sessions[id]?.pendingAsk else { return "It no longer asks anything." }
        let wanted = allow ? "allow_once" : "reject_once"
        let option =
            ask.options.first { $0.kind == wanted }
            ?? (allow ? ask.options.first : ask.options.last)
        guard let option, let connection = connection() else { return "This Mac isn't connected to a Core yet." }
        do {
            _ = try await connection.call { core in
                try await core.answerSession(
                    path: .init(id: id), body: .json(.init(askId: ask.askId, optionId: option.optionId))
                ).accepted
            }
            return nil
        } catch {
            return error.line
        }
    }

    /// Stops what a session is doing (the open one by default); it keeps its history and can be written to again.
    func stop(_ session: String? = nil) async {
        guard let id = session ?? selection else { return }
        await send { core throws(CoreError) in
            _ = try await core.call { try await $0.cancelSession(path: .init(id: id)).accepted }
        }
    }

    /// Runs one request to Core with the box busy, and keeps its failure in words.
    private func send(_ request: (CoreConnection) async throws(CoreError) -> Void) async {
        guard !sending else { return }
        guard let connection = connection() else {
            problem = "This Mac isn't connected to a Core yet."
            return
        }
        sending = true
        problem = nil
        defer { sending = false }
        do {
            try await request(connection)
        } catch {
            problem = error.line
        }
    }

    /// The list for what the person chose, at `now`.
    func list(at now: Date = .now) -> SessionList {
        SessionList(
            sessions: stores.sessions.records, projects: stores.projects.records, query: query,
            project: projectFilter, now: now)
    }

    var selected: Session? { selection.flatMap { stores.sessions[$0] } }

    /// What a session did last, from its conversation once loaded: its newest step, or the start of its newest answer.
    func lastAction(_ id: String) -> String? {
        for item in (stores.histories[id]?.items ?? []).reversed() {
            switch item.content {
            case .step(let step): return StepText.title(step)
            case .message(let message):
                // The first line, as read: Markdown marks (`code`, **bold**, "- ") left out.
                let first = message.text.split(separator: "\n").first.map(String.init) ?? ""
                let read = (try? AttributedString(markdown: first)).map { String($0.characters) } ?? first
                let line: String? = read.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "#*-")))
                if let line, !line.isEmpty { return line }
            default: continue
            }
        }
        return nil
    }

    /// The size of a session's edits, once its conversation is loaded.
    func editCounts(_ id: String) -> (added: Int, removed: Int)? {
        guard let edits = stores.histories[id]?.edits, !edits.isEmpty else { return nil }
        let counts = edits.map { DiffLine.counts(DiffLine.lines(old: $0.oldText, new: $0.newText)) }
        return (counts.map(\.added).reduce(0, +), counts.map(\.removed).reduce(0, +))
    }

    /// Opens the `n`th session in the list's order (⌘1…9).
    func jump(_ n: Int) {
        let order = list().order
        if order.indices.contains(n - 1) { selection = order[n - 1].id }
    }

    /// The project's name, or nil when this Mac doesn't know it.
    func projectName(_ id: String) -> String? { stores.projects[id]?.name }

    /// The agent's name as its machine gives it ("Claude Code"), or its id.
    func agentName(_ session: Session) -> String {
        stores.runners[session.runnerId]?.agents.first { $0.id == session.agent }?.name ?? session.agent.capitalized
    }

    /// The machine's name, or nil when this Mac doesn't know it.
    func machineName(_ id: String) -> String? { stores.runners[id]?.name }

    /// Selects the session before (-1) or after (+1) the open one, in the list's order. Nothing open picks the first.
    func move(_ delta: Int) {
        let order = list().order.map(\.id)
        guard !order.isEmpty else { return }
        guard let current = selection.flatMap(order.firstIndex(of:)) else {
            selection = order.first
            return
        }
        selection = order[max(0, min(order.count - 1, current + delta))]
    }

    func toggleFold(_ group: String) {
        if folded.contains(group) { folded.remove(group) } else { folded.insert(group) }
    }

    func toggleEarlier(_ project: String) {
        if showsEarlier.contains(project) { showsEarlier.remove(project) } else { showsEarlier.insert(project) }
    }
}

/// The side panel's tabs.
enum SidePanel: String, CaseIterable, Sendable {
    case changes, plan, files, usage

    var title: String {
        switch self {
        case .changes: "Changes"
        case .plan: "Plan"
        case .files: "Files"
        case .usage: "Usage"
        }
    }
}

/// A session's changes against its base branch, from its machine.
enum Changes: Equatable {
    case loaded([File])
    case failed(String)

    struct File: Equatable {
        let path: String
        /// added, modified, deleted or renamed.
        let status: String
        let patch: String
    }
}

/// A message sent to a session that its agent hasn't picked up yet.
struct PendingMessage: Equatable {
    let text: String
    var sentAt = Date.now
}
