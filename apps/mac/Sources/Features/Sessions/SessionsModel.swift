import AinkradKit
import AinkradUI
import AppKit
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
            // Settings → AI Sessions → Keep a draft per session: off, what was written goes when you switch away.
            if oldValue != selection, !Prefs.keepDraft.read(defaults) {
                if let oldValue {
                    replies[oldValue] = nil
                } else {
                    draft.text = ""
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
    var narrow = false
    var listOver = false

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
        let sent = draft.attachments
        var prompt = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Core wants words with a prompt: an attachment sent alone says what it is.
        if prompt.isEmpty, !sent.isEmpty { prompt = Attachment.caption(sent) }
        let body = Operations.CreateSession.Input.Body.JsonPayload(
            projectId: project.id, agent: agent, prompt: prompt, attachments: sent.isEmpty ? nil : sent.map(\.payload),
            runnerId: runner, branch: nil, mode: mode, model: model
        ).withSettings(defaults).pinned(to: login)
        await send { core throws(CoreError) in
            let session = try await core.call { try await $0.createSession(body: .json(body)).created.body.json }
            self.stores.sessions.upsert(session)
            self.noteSent(prompt, to: session.id)
            self.selection = session.id
            self.draft.text = ""
            self.draft.attachments = []
            SessionAlerts.askOnce()
        }
    }

    /// Sends what is written to the open session. Its answer arrives as updates. While it works, the message waits
    /// here, queued, and goes out when the session is ready for it.
    func sendReply() async {
        guard let id = selection else { return }
        await sendReply(reply, attached: attachments[id] ?? [], to: id, fromDraft: true)
    }

    /// Sends `text` (a picked choice) to the open session as is, leaving the draft and its attachments in the box.
    func sendReply(text: String) async {
        guard let id = selection else { return }
        await sendReply(text, to: id, fromDraft: false)
    }

    private func sendReply(_ raw: String, attached: [Attachment] = [], to id: String, fromDraft: Bool) async {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Core wants words with a prompt: an attachment sent alone says what it is.
        if text.isEmpty, !attached.isEmpty { text = Attachment.caption(attached) }
        guard !text.isEmpty else { return }
        if let session = stores.sessions[id], !session.takesPrompt, !session.state.isOver {
            if fromDraft {
                replies[id] = ""
                attachments[id] = nil
            }
            pending[id, default: []].append(PendingMessage(text: text, attachments: attached, queued: true))
            return
        }
        await prompt(text, attached: attached, to: id, clearsDraft: fromDraft)
    }

    /// Images and files waiting to go with each session's next message.
    var attachments: [String: [Attachment]] = [:]

    /// Adds images and files to the open session's next message, up to four of up to 5 MB each.
    func attach(_ items: [Attachment]) {
        guard !items.isEmpty else { return }
        // With no session open, this is the start screen's box: they go with the first prompt.
        let waiting = selection.map { attachments[$0] ?? [] } ?? draft.attachments
        let fitting = items.filter { $0.data.count <= Attachment.largest }
        if fitting.count < items.count { problem = "Each attachment can be at most 5 MB." }
        let room = Attachment.most - waiting.count
        if fitting.count > room { problem = "A message carries at most four attachments." }
        let taken = Array(fitting.prefix(max(0, room)))
        if let id = selection {
            attachments[id, default: []].append(contentsOf: taken)
        } else {
            draft.attachments.append(contentsOf: taken)
        }
    }

    func detach(_ item: Attachment) {
        if let id = selection {
            attachments[id]?.removeAll { $0 == item }
        } else {
            draft.attachments.removeAll { $0 == item }
        }
    }

    /// Attaches what a drop or a paste of files carries; true so the drop is taken.
    @discardableResult func take(_ providers: [NSItemProvider]) -> Bool {
        Attachment.load(providers) { [self] in attach([$0]) }
        return true
    }

    /// Attaches the images or files on the pasteboard; false when it holds only text, which the box takes itself.
    func paste(_ board: NSPasteboard) -> Bool {
        let found = Attachment.pasted(board)
        attach(found)
        return !found.isEmpty
    }

    /// Sends one message to a session that is ready for it. A `queued` one goes out on its own, past the busy box;
    /// `clearsDraft` empties the box and its images once Core takes it.
    private func prompt(
        _ text: String, attached: [Attachment] = [], to id: String, queued: Bool = false, clearsDraft: Bool = true
    ) async {
        let payload = attached.isEmpty ? nil : attached.map(\.payload)
        await send(queued: queued) { core throws(CoreError) in
            _ = try await core.call {
                try await $0.promptSession(path: .init(id: id), body: .json(.init(text: text, attachments: payload)))
                    .accepted
            }
            if clearsDraft {
                self.replies[id] = ""
                if self.attachments[id] == attached { self.attachments[id] = nil }
            }
            self.noteSent(text, to: id)
        }
    }

    /// Shows a message Core accepted right away, until the agent's own copy reaches the thread.
    func noteSent(_ text: String, to id: String) {
        pending[id, default: []].append(PendingMessage(text: text))
    }

    /// Drops a queued message before it goes out; its words go back in the box.
    func unqueue(_ message: PendingMessage, from id: String) {
        pending[id]?.removeAll { $0 == message }
        if reply.isEmpty, selection == id { reply = message.text }
    }

    /// Sessions holding a queued message that can take it now.
    private var readyQueues: [String] {
        pending.compactMap { id, messages in
            messages.contains(where: \.queued) && stores.sessions[id]?.takesPrompt == true ? id : nil
        }
        .sorted()
    }

    /// Sends each session's next queued message as soon as it can take one.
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
            await prompt(message.text, attached: message.attachments, to: id, queued: true)
            if problem != nil, selection == id, reply.isEmpty { reply = message.text }
        }
    }

    /// Switches the open session's mode (an id the agent offered).
    func setMode(_ mode: String) async {
        guard let id = selection else { return }
        let sent = await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.setSessionMode(path: .init(id: id), body: .json(.init(mode: mode))).accepted
            }
        }
        guard sent, let session = stores.sessions[id] else { return }
        let kind = ModeKind(mode)
        // The next AI Session starts in it too (every session started in Manual again, 2026-12-25 walk); Bypass never
        // carries over on its own.
        if kind != .bypass { defaults.set(mode, forKey: Prefs.agentMode(session.agent).key) }
        // A mode that wouldn't have asked answers what waits now: Bypass any ask, an edits-on-its-own mode only a
        // file change.
        let answers = kind == .bypass || ([.auto, .edit].contains(kind) && session.asksToChangeFiles)
        if answers, session.pendingAsk != nil { _ = await answerFromBell(id, allow: true) }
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
        return await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.answerSession(path: .init(id: id), body: .json(.init(askId: askID, optionId: option)))
                    .accepted
            }
        }
    }

    /// Tries the open session's last message again. A failed session can't take another, so it starts a new one
    /// with the same project, machine, agent and mode, and opens it.
    func retry() async {
        guard let id = selection, let session = stores.sessions[id] else { return }
        guard let text = stores.lastPrompt(of: id) else {
            problem = "There's no message to try again. Write it below."
            return
        }
        guard session.state == .failed else {
            reply = text
            await sendReply()
            return
        }
        let body = Operations.CreateSession.Input.Body.JsonPayload(
            projectId: session.projectId, agent: session.agent, prompt: text, runnerId: session.runnerId, branch: nil,
            mode: nil, model: nil
        )
        .withSettings(defaults)
        .withDefaults(
            of: SessionDraft(
                project: session.projectId, runner: session.runnerId, agent: session.agent, preset: .stored(defaults)),
            in: stores)
        await send { core throws(CoreError) in
            let again = try await core.call { try await $0.createSession(body: .json(body)).created.body.json }
            self.stores.sessions.upsert(again)
            self.noteSent(text, to: again.id)
            self.selection = again.id
        }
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

    /// Shows a toast (with Undo) in the shell; set by the app.
    @ObservationIgnored var showToast: (ToastItem) -> Void = { _ in }
    /// Opens a machine's page in Machines (the start page's "No agent is ready on …").
    @ObservationIgnored var openMachine: (String) -> Void = { _ in }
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

    /// Puts a session's files back as a checkpoint holds them, then reads the changes again.
    func rewind(_ id: String, to checkpoint: String) async {
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.rewindSession(path: .init(id: id), body: .json(.init(checkpoint: checkpoint))).noContent
            }
            self.showToast(ToastItem("Files put back as they were before that message"))
        }
        await loadChanges(id)
    }

    /// Takes one hunk of a session's changes back (in `repo`, across repos), then reads the changes again.
    func revert(_ id: String, patch: String, repo: String? = nil) async {
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.revertSessionHunk(path: .init(id: id), body: .json(.init(repo: repo, patch: patch)))
                    .noContent
            }
        }
        await loadChanges(id)
    }

    /// The session whose branch is being pushed for a pull request.
    var pushing: String?
    /// The session whose branch is being renamed (Rename Branch…), and in which repo across repos.
    var naming: String?
    var namingRepo: String?

    /// Stops what a session is doing (the open one by default); it keeps its history and can be written to again.
    func stop(_ session: String? = nil) async {
        guard let id = session ?? selection else { return }
        await send { core throws(CoreError) in
            _ = try await core.call { try await $0.cancelSession(path: .init(id: id)).accepted }
        }
    }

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
