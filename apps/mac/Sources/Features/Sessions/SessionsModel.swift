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

    /// The open session's id, or nil for none. Kept across launches, in the first window.
    var selection: String? {
        didSet {
            if remembers { UserDefaults.standard.set(selection, forKey: Self.selectionKey) }
            listOver = false
            // A shell starts only when Terminal is picked: another AI Session's panel doesn't open on it.
            if oldValue != selection, panel == .terminal { panel = .changes }
            // Settings → AI Sessions → Keep a draft per session: off, what was written goes when you switch away.
            if oldValue != selection, !Prefs.keepDraft.read(defaults) {
                if let oldValue {
                    replies[oldValue] = nil
                    attachments[oldValue] = nil
                } else {
                    draft.prompt = PromptDraft()
                    draft.attachments = []
                }
            }
        }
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
    /// Too narrow for the list beside the conversation (a tiled third): the list slides over it, only when asked.
    var narrow = false { didSet { if !narrow { listOver = false } } }
    var listOver = false

    /// The next AI Session, while it is being written on the start screen.
    var draft = SessionDraft()
    /// What is being written to each session, so switching away keeps it.
    private var replies: [String: PromptDraft] = [:]
    /// What is being written to the open session.
    var reply: String {
        get { selection.flatMap { replies[$0]?.text } ?? "" }
        set { if let selection { replies[selection, default: PromptDraft()].text = newValue } }
    }
    /// `reply` as the prompt box edits it.
    var editedReply: String {
        get { reply }
        set { if let selection { replies[selection, default: PromptDraft()].edited = newValue } }
    }

    /// Puts a message that didn't go out back in its session's box, as it was written, with what was attached: only
    /// into the open box, and only while it is empty.
    private func restore(_ message: PendingMessage, to id: String) {
        guard selection == id, reply.isEmpty, attached.isEmpty else { return }
        // Attachments sent alone went out under a line of the app's, which is nobody's draft.
        let alone = !message.attachments.isEmpty && message.text == Attachment.caption(message.attachments)
        if !alone { replies[id] = PromptDraft(text: message.text, pasted: message.pasted) }
        attachments[id] = message.attachments
    }
    /// Messages Core accepted that the agent hasn't picked up yet: shown at once, until its own copy arrives.
    private(set) var pending: [String: [PendingMessage]] = [:]
    /// The line of a session to bring into view, until its thread did.
    var landing: Landing?
    /// The side panel's open tab, or nil when it is closed.
    var panel: SidePanel? { didSet { if (panel == nil) != (oldValue == nil) { panelToggled(panel != nil) } } }
    /// The panel opened or closed: its shells are decided there and not by a view (`AppWindows` sets it).
    @ObservationIgnored var panelToggled: (Bool) -> Void = { _ in }
    /// Each session's changes against its base, as the machine last reported them.
    private(set) var changes: [String: Changes] = [:]
    /// Bumped by each message you send: the thread goes to it, wherever you were reading.
    private(set) var sends = 0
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

    /// Where Settings' session defaults are read (Settings → AI Sessions); tests pass their own.
    @ObservationIgnored let defaults: UserDefaults
    /// It keeps the open session across launches: the first window does, one New Window opened starts empty.
    @ObservationIgnored private let remembers: Bool

    init(
        stores: CoreStores, defaults: UserDefaults = .standard, remembers: Bool = true,
        connection: @escaping @MainActor () -> CoreConnection?
    ) {
        self.stores = stores
        self.defaults = defaults
        self.remembers = remembers
        self.connection = connection
        selection = remembers ? UserDefaults.standard.string(forKey: Self.selectionKey) : nil
        draft.preset = .stored(defaults)
        watchQueue()
    }

    private static let selectionKey = "sessions.selection"

    // MARK: Starting and writing

    /// Shows the start screen with the cursor in its box: New AI Session.
    func startNew() {
        selection = nil
        draft.preset = .stored(defaults)
        draft.account = nil
        problem = nil
        sidebarHidden = false
        focusRequest += 1
    }

    /// Answers the shell's New AI Session (⌘N, the launcher, the button) once per request; `starts` false only marks it
    /// answered (a window opened after it was asked).
    func answerNewSession(_ request: Int, starts: Bool = true) {
        guard request != answeredNewSession else { return }
        answeredNewSession = request
        if starts { startNew() }
    }

    /// Starts the draft as a new AI Session, then opens it.
    func start() async {
        guard let project = draft.project(in: stores) else {
            problem = "Add a project first: an AI Session works in one."
            return
        }
        guard !draft.noMachineOnline(in: stores) else {
            problem = "No machine is online. An AI Session can start once a machine connects."
            return
        }
        let runner = draft.pinned(in: stores)?.id
        guard let agent = draft.agent(in: stores) else {
            problem = "No agent is ready to start. Add an account in Settings, or set an agent up on a machine."
            return
        }
        let mode = draft.startMode(in: stores)
        let model = draft.startModel(in: stores)
        let login = draft.loginID(in: stores)
        let attached = draft.attachments
        let (prompt, marks) = Attachment.words(
            draft.text.trimmingCharacters(in: .whitespacesAndNewlines), pasted: draft.prompt.pasted, with: attached)
        let pasted = marks.ranges(in: prompt)
        let body = Operations.CreateSession.Input.Body.JsonPayload(
            projectId: project.id, agent: agent, prompt: prompt,
            attachments: attached.isEmpty ? nil : attached.map(\.payload), pasted: pasted.isEmpty ? nil : pasted,
            typed: marks.typed(in: prompt), runnerId: runner, branch: nil, mode: mode, model: model
        ).withSettings(defaults).pinned(to: login).starting(on: draft.start(in: project))
        await send { core throws(CoreError) in
            let session = try await core.call { try await $0.createSession(body: .json(body)).created.body.json }
            self.stores.sessions.upsert(session)
            self.noteSent(prompt, with: attached, to: session.id)
            self.selection = session.id
            self.draft.sent(attached)
            SessionAlerts.askOnce()
        }
    }

    /// Sends what is written to the open session. Its answer arrives as updates. While it works, the message waits
    /// here, queued, and goes out when the session is ready for it.
    func sendReply() async {
        guard let id = selection else { return }
        await sendReply(
            reply, with: attachments[id] ?? [], pasted: replies[id]?.pasted ?? PastedText(), to: id, fromDraft: true)
    }

    /// Sends `text` (a picked choice) to the open session as is, leaving the draft and its attachments in the box.
    /// The words are the agent's, so all of it is marked as not typed.
    func sendReply(text: String) async {
        guard let id = selection else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        await sendReply(text, pasted: .foreign(text), to: id, fromDraft: false)
    }

    private func sendReply(
        _ raw: String, with attached: [Attachment] = [], pasted: PastedText = PastedText(), to id: String,
        fromDraft: Bool
    ) async {
        let (text, pasted) = Attachment.words(
            raw.trimmingCharacters(in: .whitespacesAndNewlines), pasted: pasted, with: attached)
        guard !text.isEmpty else { return }
        sends += 1
        let names = attached.map(\.name)
        var message = PendingMessage(text: text, attachments: attached, names: names, pasted: pasted)
        if let session = stores.sessions[id], !session.takesPrompt, !session.state.isOver {
            if fromDraft {
                replies[id] = nil
                attachments[id] = nil
            }
            message.queued = true
            pending[id, default: []].append(message)
            // A plan waits for a yes or a no. Words typed instead are the no, with what to change: sent back, the
            // agent's turn ends and the message goes out. Queued alone, it waited behind the card it answered.
            if let plan = session.planToSendBack { _ = await answer(plan.askID, option: plan.option, of: id) }
            return
        }
        await prompt(message, to: id, clearsDraft: fromDraft)
    }

    /// Images and files waiting to go with each session's next message (`attached` is the open box's).
    var attachments: [String: [Attachment]] = [:]

    /// Sends one message to a session that is ready for it. A `queued` one goes out on its own, past the busy box;
    /// `clearsDraft` empties the box and what is attached once Core takes it.
    private func prompt(_ message: PendingMessage, to id: String, queued: Bool = false, clearsDraft: Bool = true) async
    {
        let attached = message.attachments.isEmpty ? nil : message.attachments.map(\.payload)
        let pasted = message.pasted.ranges(in: message.text)
        let body = Operations.PromptSession.Input.Body.JsonPayload(
            text: message.text, attachments: attached, pasted: pasted.isEmpty ? nil : pasted,
            typed: message.pasted.typed(in: message.text))
        await send(queued: queued) { core throws(CoreError) in
            _ = try await core.call { try await $0.promptSession(path: .init(id: id), body: .json(body)).accepted }
            if clearsDraft {
                self.replies[id] = nil
                // Only what went out: more can have been attached while it was on its way.
                self.attachments[id]?.removeAll(where: message.attachments.contains)
            }
            self.noteSent(message.text, with: message.attachments, to: id)
        }
    }

    /// Shows a message Core accepted right away, until the agent's own copy reaches the thread.
    func noteSent(_ text: String, with attached: [Attachment] = [], to id: String) {
        pending[id, default: []].append(PendingMessage(text: text, names: attached.map(\.name)))
    }

    /// Drops a queued message before it goes out; its words and attachments go back in the box.
    func unqueue(_ message: PendingMessage, from id: String) {
        pending[id]?.removeAll { $0 == message }
        restore(message, to: id)
    }

    /// Sessions holding a queued message that can take it now.
    private var readyQueues: [String] {
        pending.compactMap { id, messages in
            messages.contains(where: \.queued) && stores.sessions[id]?.takesPrompt == true ? id : nil
        }
        .sorted()
    }

    /// Sends each session's next queued message as soon as it can take one: its turn ended, or it was stopped.
    private func watchQueue() {
        withObservationTracking {
            _ = readyQueues
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.flushQueues()
                self.watchQueue()
            }
        }
    }

    /// A second window closed: what it queued for its sessions is sent from here, never dropped.
    func takeQueue(from other: SessionsModel) {
        for (id, messages) in other.pending {
            let queued = messages.filter(\.queued)
            if !queued.isEmpty { pending[id, default: []] += queued }
        }
    }

    private func flushQueues() async {
        for id in readyQueues {
            guard let index = pending[id]?.firstIndex(where: \.queued), let message = pending[id]?[index] else {
                continue
            }
            pending[id]?.remove(at: index)
            await prompt(message, to: id, queued: true)
            if problem != nil { restore(message, to: id) }
        }
    }

    /// The requests just answered here: their card leaves at the click, and comes back if the answer didn't go out.
    /// It stayed, dimmed and with live-looking buttons, until Core said so (2027-01-01 walk).
    private(set) var answered: Set<String> = []
    /// The plan requests whose plan was on screen to its end (`askKey`).
    var readPlans: Set<String> = []

    /// Switches the open session's mode (an id the agent offered). It stays in that session: the mode new sessions
    /// start in is Settings' alone (one session switched to Auto made every later one start in Auto, 2027-01-01 walk).
    /// A mode change answers no request: the one open keeps waiting for its own buttons.
    func setMode(_ mode: String, of session: String? = nil) async {
        guard let id = session ?? selection else { return }
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.setSessionMode(path: .init(id: id), body: .json(.init(mode: mode))).accepted
            }
        }
    }

    /// Changes one of the open session's agent settings, like its model; the agent reports the result.
    func setConfig(_ option: String, to value: String, saying toast: String? = nil) async {
        guard let id = selection else { return }
        let sent = await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.setSessionConfig(path: .init(id: id), body: .json(.init(id: option, value: value)))
                    .accepted
            }
        }
        if sent, let toast { showToast(ToastItem(toast)) }
    }

    /// Ends the open session and frees its agent; its history stays.
    func end(_ id: String) async {
        await send { core throws(CoreError) in
            _ = try await core.call { try await $0.endSession(path: .init(id: id)).accepted }
        }
    }

    /// Opens the side panel on a tab.
    func open(_ tab: SidePanel) {
        withAnimation(Motion.out(Motion.move)) { panel = tab }
    }

    /// Shows the side panel on Changes, or on the plan that waits, or hides it (⌥⌘P).
    func togglePanel() {
        let waits = selected.flatMap { stores.histories[$0.id]?.openAsk?.plan } != nil
        withAnimation(Motion.out(Motion.move)) { panel = panel == nil ? SidePanel.opening(planWaits: waits) : nil }
    }

    /// Asks the session's machine for its changes against the base branch.
    func loadChanges(_ id: String) async {
        guard let connection = connection() else { return }
        do {
            let files = try await connection.call { core in
                try await core.getSessionDiff(path: .init(id: id)).ok.body.json.files
            }
            changes[id] = .loaded(
                files.map { Changes.File(path: $0.path, status: $0.status.rawValue, patch: $0.patch, repo: $0.repo) })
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

    /// Answers what a session asks (the open one when `session` is nil, e.g. a project's Now row names its own); the
    /// thread and the list follow from Core's updates.
    /// True once Core took the answer; false when it refused, or another call was still on its way.
    @discardableResult
    func answer(_ askID: String, option: String, of session: String? = nil) async -> Bool {
        guard let id = session ?? selection else { return false }
        return await answering(askID, of: id) { core throws(CoreError) in
            _ = try await core.call {
                try await $0.answerSession(path: .init(id: id), body: .json(.init(askId: askID, optionId: option)))
                    .accepted
            }
        }
    }

    /// Sends what answers a request: its card leaves at the click, and comes back if the answer didn't go.
    func answering(
        _ askID: String, of session: String, _ request: (CoreConnection) async throws(CoreError) -> Void
    ) async -> Bool {
        let key = Self.askKey(session, askID)
        answered.insert(key)
        let sent = await send(request)
        if !sent { answered.remove(key) }
        return sent
    }

    /// Tries the open session's last message again. A failed session can't take another, so it starts a new one
    /// with the same project, machine, agent and mode, and opens it.
    func retry() async {
        guard let id = selection, let session = stores.sessions[id] else { return }
        guard !lastCarriedAttachments(id) else {
            let next = session.state == .failed ? "Start a new AI Session with them" : "Send it again with them"
            problem = "That message's images and files weren't kept. \(next) attached."
            return
        }
        guard let text = stores.lastPrompt(of: id) else {
            problem = "There's no message to try again. Write it below."
            return
        }
        guard session.state == .failed else {
            reply = text
            await sendReply()
            return
        }
        // The one it replaces is put away: it would sit in "Needs you" beside its own retry.
        if await startAgain(session, text) { await edit(id, .init(archived: true)) }
    }

    /// Answers a session's request from outside its window (the bell, the launcher): allow once, or deny once. Returns
    /// why it failed, if it did. `askID` is the request that was on show: a later one is never answered unread.
    func answerFromBell(_ id: String, allow: Bool, ask askID: String) async -> String? {
        guard let session = stores.sessions[id], let ask = session.pendingAsk else {
            return "It no longer asks anything."
        }
        guard ask.askId == askID else { return "It asks something else now. Open the AI Session to read it." }
        guard let option = session.answerOption(allow: allow) else {
            return "It offers no “\(allow ? "Allow once" : "Deny")”. Open the AI Session to answer it."
        }
        guard let connection = connection() else { return "This Mac isn't connected to a Core yet." }
        // One answer a request: a second click while the first is on its way sends nothing.
        let key = Self.askKey(id, ask.askId)
        guard answered.insert(key).inserted else { return nil }
        do {
            _ = try await connection.call { core in
                try await core.answerSession(
                    path: .init(id: id), body: .json(.init(askId: ask.askId, optionId: option))
                ).accepted
            }
            return nil
        } catch {
            answered.remove(key)
            return error.line
        }
    }

    /// Shows a toast (with Undo) in the shell; set by the app.
    @ObservationIgnored var showToast: (ToastItem) -> Void = { _ in }
    /// Whether its window has its screen to itself (`Strip.isAlone`); set by the app.
    @ObservationIgnored var aloneOnScreen: () -> Bool = { true }
    /// Opens a machine's page in Machines (the start page's "No agent is ready on …").
    @ObservationIgnored var openMachine: (String) -> Void = { _ in }
    /// Opens a project's settings in Projects (what the start page says a session will use).
    @ObservationIgnored var openProjectSettings: (String) -> Void = { _ in }
    /// The session whose name is being edited in the header.
    var renaming: String?

    /// Each session's files, for `@` mentions, once loaded.
    var files: [String: [String]] = [:]

    /// Loads a session's files from its machine, once.
    func loadFiles(_ id: String) async {
        guard files[id] == nil, let connection = connection() else { return }
        files[id] = []
        let listed = try? await connection.call {
            try await $0.listSessionFiles(path: .init(id: id)).ok.body.json.files
        }
        // A failed read leaves it unloaded, so the next "@" tries again.
        files[id] = listed
    }

    /// The session whose branch is being pushed for a pull request.
    var pushing: String?
    /// The pull request sheet that is open, and what for.
    var pullRequestAsk: PullRequestAsk?
    /// The session whose branch is being renamed (Rename Branch…), and in which repo across repos.
    var naming: String?
    var namingRepo: String?

    /// Sessions you told to Keep Going past the load guard (`SessionGuard`), each until when.
    var keptGoing: [String: Date] = [:]

    /// Runs one request to Core with the box busy, and keeps its failure in words. A `queued` message goes out whether
    /// or not the box is busy, and leaves it as it is: only the person's own requests make it busy.
    @discardableResult
    func send(queued: Bool = false, _ request: (CoreConnection) async throws(CoreError) -> Void) async -> Bool {
        guard queued || !sending else { return false }
        guard let connection = connection() else {
            problem = "This Mac isn't connected to a Core yet."
            return false
        }
        if !queued { sending = true }
        problem = nil
        defer { if !queued { sending = false } }
        do {
            try await request(connection)
            return true
        } catch {
            problem = error.line
            return false
        }
    }
}
