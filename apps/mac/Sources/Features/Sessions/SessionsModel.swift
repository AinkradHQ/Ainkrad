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
        watchQueue()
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
        let mode = draft.startMode(in: stores)
        let model = draft.startModel(in: stores)
        let prompt = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        await send { core throws(CoreError) in
            let session = try await core.call {
                try await $0.createSession(
                    body: .json(
                        .init(
                            projectId: project.id, agent: agent, prompt: prompt, runnerId: runner, branch: nil,
                            mode: mode, model: model))
                ).created.body.json
            }
            self.stores.sessions.upsert(session)
            self.noteSent(prompt, to: session.id)
            self.selection = session.id
            self.draft.text = ""
            SessionAlerts.askOnce()
        }
    }

    /// Sends what is written to the open session. Its answer arrives as updates. While it works, the message waits
    /// here, queued, and goes out when the session is ready for it.
    func sendReply() async {
        guard let id = selection else { return }
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let images = attachments[id] ?? []
        if let session = stores.sessions[id], !session.takesPrompt, !session.state.isOver {
            replies[id] = ""
            attachments[id] = nil
            pending[id, default: []].append(PendingMessage(text: text, images: images, queued: true))
            return
        }
        await prompt(text, images: images, to: id)
    }

    /// Images waiting to go with each session's next message.
    var attachments: [String: [ImageAttachment]] = [:]

    /// Adds images to the open session's next message, up to four of up to 5 MB each.
    func attach(_ images: [ImageAttachment]) {
        guard let id = selection, !images.isEmpty else { return }
        let fitting = images.filter { $0.data.count <= ImageAttachment.largest }
        if fitting.count < images.count { problem = "Each image can be at most 5 MB." }
        let room = ImageAttachment.most - (attachments[id]?.count ?? 0)
        if fitting.count > room { problem = "A message carries at most four images." }
        attachments[id, default: []].append(contentsOf: fitting.prefix(max(0, room)))
    }

    func detach(_ image: ImageAttachment) {
        guard let id = selection else { return }
        attachments[id]?.removeAll { $0 == image }
    }

    /// Sends one message to a session that is ready for it.
    private func prompt(_ text: String, images: [ImageAttachment] = [], to id: String) async {
        let payload = images.isEmpty ? nil : images.map(\.payload)
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.promptSession(path: .init(id: id), body: .json(.init(text: text, attachments: payload)))
                    .accepted
            }
            self.replies[id] = ""
            if self.attachments[id] == images { self.attachments[id] = nil }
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

    private func flushQueues() async {
        for id in readyQueues {
            guard let index = pending[id]?.firstIndex(where: \.queued), let message = pending[id]?[index] else {
                continue
            }
            pending[id]?.remove(at: index)
            let saved = sending
            sending = false
            await prompt(message.text, images: message.images, to: id)
            sending = saved
            if problem != nil, selection == id, reply.isEmpty { reply = message.text }
        }
    }

    /// The messages still waiting: those the thread doesn't show yet.
    func waiting(_ id: String) -> [PendingMessage] {
        guard let queued = pending[id], !queued.isEmpty else { return [] }
        var sent = (stores.histories[id]?.items ?? []).suffix(40).compactMap { item -> String? in
            if case .user(let text) = item.content { text } else { nil }
        }
        return queued.filter { message in
            guard !message.queued, let index = sent.firstIndex(of: message.text) else { return true }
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

    /// Tries the open session's last message again. A failed session can't take another, so it starts a new one
    /// with the same project, machine, agent and mode, and opens it.
    func retry() async {
        guard let id = selection, let session = stores.sessions[id] else { return }
        let last = (stores.histories[id]?.items ?? []).reversed().lazy.compactMap { item -> String? in
            if case .user(let text) = item.content { text } else { nil }
        }.first
        guard let text = last ?? session.prompt, !text.isEmpty else {
            problem = "There's no message to try again. Write it below."
            return
        }
        guard session.state == .failed else {
            reply = text
            await sendReply()
            return
        }
        await send { core throws(CoreError) in
            let again = try await core.call {
                try await $0.createSession(
                    body: .json(
                        .init(
                            projectId: session.projectId, agent: session.agent, prompt: text,
                            runnerId: session.runnerId, branch: nil, mode: nil, model: nil))
                ).created.body.json
            }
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
        files[id] = listed ?? []
        if listed == nil { files[id] = nil }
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

    /// Takes one hunk of a session's changes back, then reads the changes again.
    func revert(_ id: String, patch: String) async {
        await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.revertSessionHunk(path: .init(id: id), body: .json(.init(patch: patch))).noContent
            }
        }
        await loadChanges(id)
    }

    /// The session whose branch is being pushed for a pull request.
    var pushing: String?

    /// Commits and pushes the session's branch, opens a pull request, and shows it in the browser.
    /// The session whose branch is being renamed (Rename Branch…).
    var naming: String?

    /// Pushes one of the session's branches (`branch`, or the one the agent is on) and opens its pull request, then
    /// shows it. Changes the agent made without a branch go up on one named from the session's title. With `update`,
    /// the pull request is open already: its new changes go up to it, and a toast says so.
    func openPullRequest(_ id: String, branch: String? = nil, update: Bool = false) async {
        guard let session = stores.sessions[id] else { return }
        let name = branch ?? session.branch ?? session.suggestedBranch
        pushing = id
        defer { pushing = nil }
        await send { core throws(CoreError) in
            let session = try await core.call {
                try await $0.openSessionPullRequest(path: .init(id: id), body: .json(.init(branch: name))).ok.body.json
            }
            self.stores.sessions.upsert(session)
            if update {
                self.showToast(ToastItem("Pull request is up to date"))
            } else if let url = session.pullRequest(name) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Renames the branch the session is on, or names one for changes made without.
    func nameBranch(_ id: String, to name: String) async {
        naming = nil
        await send { core throws(CoreError) in
            let session = try await core.call {
                try await $0.nameSessionBranch(path: .init(id: id), body: .json(.init(name: name))).ok.body.json
            }
            self.stores.sessions.upsert(session)
        }
    }

    /// Renames a session; a blank name keeps the old one.
    func rename(_ id: String, to title: String) async {
        renaming = nil
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != stores.sessions[id]?.title else { return }
        await edit(id, .init(title: title))
    }

    /// Archives a session (out of the list, still found by Find), with Undo; or brings it back.
    func archive(_ id: String, _ archived: Bool = true) async {
        await edit(id, .init(archived: archived))
        if archived, problem == nil {
            if selection == id { selection = nil }
            showToast(
                ToastItem(
                    "AI Session archived", help: "Find still finds it",
                    action: .undo { [weak self] in Task { await self?.archive(id, false) } }))
        }
    }

    /// Deletes an ended session from every list, with Undo.
    func delete(_ id: String) async {
        await send { core throws(CoreError) in
            _ = try await core.call { try await $0.deleteSession(path: .init(id: id)).noContent }
            self.stores.sessions.remove(id)
            if self.selection == id { self.selection = nil }
            self.showToast(
                ToastItem(
                    "AI Session deleted",
                    action: .undo { [weak self] in Task { await self?.restore(id) } }))
        }
    }

    private func restore(_ id: String) async {
        await send { core throws(CoreError) in
            let session = try await core.call { try await $0.restoreSession(path: .init(id: id)).ok.body.json }
            self.stores.sessions.upsert(session)
            self.selection = session.id
        }
    }

    private func edit(_ id: String, _ body: Operations.UpdateSession.Input.Body.JsonPayload) async {
        await send { core throws(CoreError) in
            let session = try await core.call {
                try await $0.updateSession(path: .init(id: id), body: .json(body)).ok.body.json
            }
            self.stores.sessions.upsert(session)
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
        // Archived sessions leave the list; Find still finds them.
        let sessions = query.isEmpty ? stores.sessions.records.filter { $0.archived != true } : stores.sessions.records
        return SessionList(
            sessions: sessions, projects: stores.projects.records, query: query,
            project: projectFilter, now: now)
    }

    var selected: Session? { selection.flatMap { stores.sessions[$0] } }

    /// What a session did last, from its conversation once loaded: its newest step, or the start of its newest answer.
    func lastAction(_ id: String) -> String? {
        for item in (stores.histories[id]?.items ?? []).reversed() {
            switch item.content {
            case .step(let step): return StepText.title(step)
            case .message(let message):
                if let sentence = Self.firstSentence(message.text) { return sentence }
            default: continue
            }
        }
        return nil
    }

    /// The first sentence of prose in an answer, as read: code blocks and tables skipped, Markdown marks left out.
    nonisolated static func firstSentence(_ text: String) -> String? {
        var fenced = false
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                fenced.toggle()
                continue
            }
            if fenced || line.hasPrefix("|") || line.hasPrefix(">") { continue }
            let read = (try? AttributedString(markdown: line)).map { String($0.characters) } ?? line
            let plain = read.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "#*-")))
            guard !plain.isEmpty else { continue }
            if let end = plain.range(of: ". ") { return String(plain[...end.lowerBound]) }
            if let end = plain.range(of: ": ") { return String(plain[..<end.lowerBound]) }
            return plain
        }
        return nil
    }

    /// The paths that differ on the session's branch, once read.
    func changedPaths(_ id: String) -> [String] {
        guard case .loaded(let files) = changes[id] else { return [] }
        return files.map(\.path)
    }

    /// The size of what's on the session's branch: the machine's diff once read, else the edits in its conversation.
    /// A file made by a command is only in the first.
    func changeCounts(_ id: String) -> (added: Int, removed: Int)? {
        guard case .loaded(let files) = changes[id] else { return editCounts(id) }
        guard !files.isEmpty else { return nil }
        let counts = files.map { DiffLine.counts(DiffLine.lines(patch: $0.patch)) }
        return (counts.map(\.added).reduce(0, +), counts.map(\.removed).reduce(0, +))
    }

    /// The size of a session's edits, once its conversation is loaded.
    private func editCounts(_ id: String) -> (added: Int, removed: Int)? {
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

    /// What the session's machine says about its agent: its name, modes and models.
    func agentInfo(_ session: Session) -> Components.Schemas.AgentInfo? {
        stores.runners[session.runnerId]?.agents.first { $0.id == session.agent }
    }

    /// The agent's name as its machine gives it ("Claude Code"), or its id. The one name used everywhere.
    func agentName(_ session: Session) -> String {
        agentInfo(session)?.name ?? session.agent.capitalized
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

/// A message for a session that its agent hasn't picked up yet: sent and on its way, or queued here until the
/// session can take it.
struct PendingMessage: Equatable {
    let text: String
    var images: [ImageAttachment] = []
    var queued = false
    var sentAt = Date.now
}

extension Session {
    /// Core takes a new message now: it waits for one, or was interrupted.
    var takesPrompt: Bool { state == .waiting || state == .interrupted }
    /// Its files can be put back: the agent isn't working on them.
    /// Its branch can go up as a pull request: the agent isn't in the middle of a step.
    var canOpenPullRequest: Bool { takesPrompt || state.isOver }
    var canRewind: Bool { ![.starting, .working, .asking].contains(state) }
    /// The pull request opened from one of its branches, if there is one.
    func pullRequest(_ branch: String?) -> URL? {
        (branches ?? []).first { $0.name == branch }?.prUrl.flatMap(URL.init(string:))
    }
    /// A name for changes the agent made without a branch, the way a developer would write it: a type from the
    /// title's words (`fix/`, `docs/`, `test/`, else `feat/`) and the title as a slug.
    var suggestedBranch: String {
        let words = title.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
        let type =
            if words.contains(where: { ["fix", "bug", "broken", "crash", "error"].contains($0) }) {
                "fix"
            } else if words.contains(where: { ["readme", "docs", "doc", "documentation", "md"].contains($0) }) {
                "docs"
            } else if words.contains(where: { ["test", "tests"].contains($0) }) {
                "test"
            } else {
                "feat"
            }
        let slug = words.prefix(6).joined(separator: "-")
        return "\(type)/\(slug.isEmpty ? "change" : String(slug.prefix(48)))"
    }
}
