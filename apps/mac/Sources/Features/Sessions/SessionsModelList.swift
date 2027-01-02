import AinkradKit
import AinkradUI
import Foundation
import SwiftUI

/// The list and its keys: what it shows, how to move through it, and the names it reads from the stores.
extension SessionsModel {
    /// The list for what the person chose, at `now`.
    func list(at now: Date = .now) -> SessionList {
        // Archived sessions leave the list; Find still finds them.
        let sessions = query.isEmpty ? stores.sessions.records.filter { $0.archived != true } : stores.sessions.records
        return SessionList(
            sessions: sessions, projects: stores.projects.records, query: query,
            project: projectFilter,
            // A start held for the person's decision needs them too: under "Working" it only looked slow.
            needing: Set(sessions.filter { guardNote($0, now: now) != nil || stores.held($0.id) }.map(\.id)),
            now: now)
    }

    /// The messages still waiting: those the thread doesn't show yet.
    func waiting(_ id: String) -> [PendingMessage] {
        // The whole thread: a busy turn pushes your message far back (OpenCode's reached 60 rows).
        var sent = (stores.histories[id]?.items ?? []).compactMap { item -> String? in
            if case .user(let text) = item.content { text } else { nil }
        }
        var queued = pending[id] ?? []
        // Started from a project's page, another window or another device: nothing was noted here, but the session
        // keeps its first prompt. Its thread showed only "Working…" until the agent answered (2027-01-01 walk).
        // Only while it starts or works: one that failed before its agent read the prompt isn't waiting for it.
        if queued.isEmpty, sent.isEmpty, stores.histories.loaded.contains(id), let session = stores.sessions[id],
            session.state.isRunning, let prompt = session.prompt, !prompt.isEmpty
        {
            queued = [PendingMessage(text: prompt, sentAt: session.createdAt)]
        }
        return queued.filter { message in
            guard !message.queued, let index = sent.firstIndex(of: message.text) else { return true }
            sent.remove(at: index)
            return false
        }
    }

    var selected: Session? { selection.flatMap { stores.sessions[$0] } }

    /// What a session did last, from its conversation once loaded: its newest step, or the start of its newest answer.
    func lastAction(_ id: String) -> String? {
        let live = stores.sessions[id]?.state.isRunning == true
        for item in (stores.histories[id]?.items ?? []).reversed() {
            switch item.content {
            case .step(let step): return StepText.row(step, live: live)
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
        return DiffLine.total(files.map { DiffLine.counts(DiffLine.lines(patch: $0.patch)) })
    }

    /// Whether there is anything to review: the machine's diff once read, else any edit in the conversation. Counting
    /// the lines is `changeCounts`, which costs far more.
    func hasChanges(_ id: String) -> Bool {
        if case .loaded(let files) = changes[id] { return !files.isEmpty }
        return stores.histories[id]?.edits(in: id).isEmpty == false
    }

    /// Whether its branch may hold work to push: the machine's diff says so once read; before that (a row whose AI
    /// Session was never opened), its edits or a branch it made.
    func mayHaveChanges(_ session: Session) -> Bool {
        if case .loaded = changes[session.id] { return hasChanges(session.id) }
        return hasChanges(session.id) || session.branch != nil
    }

    /// The size of a session's edits, once its conversation is loaded.
    private func editCounts(_ id: String) -> (added: Int, removed: Int)? {
        guard let edits = stores.histories[id]?.edits(in: id), !edits.isEmpty else { return nil }
        return StepText.counts(edits)
    }

    /// Opens the `n`th session in the list's order (⌘1…9).
    func jump(_ n: Int) {
        let order = list().order
        if order.indices.contains(n - 1) { show(order[n - 1].id) }
    }

    /// The project's name, or nil when this Mac doesn't know it.
    func projectName(_ id: String) -> String? { stores.projects[id]?.name }

    /// What the session's machine says about its agent: its name, modes and models.
    func agentInfo(_ session: Session) -> Components.Schemas.AgentInfo? { stores.agentInfo(session) }

    /// The agent's name, as everywhere else (`CoreStores.agentName`).
    func agentName(_ session: Session) -> String { stores.agentName(session) }

    /// Another session that isn't put away carries the same title.
    func sharesTitle(_ session: Session) -> Bool {
        stores.sessions.records.contains { $0.id != session.id && $0.title == session.title && $0.archived != true }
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

    /// Hides or shows the list (⌃⌘S), so the conversation can take the whole window. In a narrow window it slides the
    /// list over the conversation instead.
    func toggleSidebar() {
        withAnimation(Motion.out(Motion.move)) {
            if narrow { listOver.toggle() } else { sidebarHidden.toggle() }
        }
    }

    /// Opens a session: from the list, ⌘1…⌘9, a notification, a project, a start. Settings may open it in Focus: only
    /// the conversation, the list hidden until ⇧⌘F or ⌃⌘S (a narrow window's list already slides away).
    func show(_ id: String) {
        selection = id
        guard Prefs.sessionsStartInFocus.read(defaults), !narrow, !sidebarHidden, aloneOnScreen() else { return }
        withAnimation(Motion.out(Motion.move)) { sidebarHidden = true }
    }

    /// Shows a session at one of its lines: "Open Session" on a search hit or on a memory's source.
    func show(_ id: String, at seq: Int) {
        show(id)
        landing = Landing(session: id, seq: seq)
    }

    /// Shows a session with what it changed beside it: Review on a project's page.
    func review(_ id: String) {
        show(id)
        panel = .changes
    }

    /// Shows the list, beside the conversation or, in a narrow window, over it.
    func showList() {
        if narrow { listOver = true } else { sidebarHidden = false }
    }
}

/// A line of a session to land on: the `seq` of the row in its history.
struct Landing: Equatable {
    let session: String
    let seq: Int
}
