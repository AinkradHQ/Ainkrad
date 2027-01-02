import AinkradKit
import AinkradUI
import Foundation

/// The open project's page, as the person left it: the section, the timeline loaded so far and where it is scrolled to,
/// and the branches picked for deletion.
struct ProjectPageState: Equatable {
    var section = ProjectSection.overview
    var timeline = TimelineState()
    /// The branches ticked on Branches & Pull Requests ("repo/name"); none until the person ticks one.
    var picked: Set<String> = []
    /// Which branches that page shows.
    var branchKind = BranchKind.all
    /// What the header's field starts from: the project, or a repo picked in Repos.
    var focus = StartFocus.project
    /// The pull request or branch row whose own field is open under it.
    var inline: StartFocus?
    /// Delete Branches… is asking.
    var confirmingDelete = false
    /// Rename…'s sheet, from the ••• menu or the menu bar.
    var renaming = false
    /// The header field asks for the cursor (a repo's "Start from here").
    var focusRequest = 0
    /// The waiting session whose choices are open under its row: "<id> now" or "<id> pulse".
    var answering: String?
    /// Pulse's quiet rows for what was just done there, oldest first (the mockup's `doneRows`).
    var done: [PulseDone] = []
    /// The AI Session just started, highlighted in Now for a moment.
    var fresh: String?
    /// Branches deleted here ("repo/name"), hidden until the facts no longer list them.
    var gone: Set<String> = []
    /// Remove Repo… is asking about this repo.
    var removing: Components.Schemas.ProjectRepo?
    /// Delete Project… is asking.
    var deleting = false
}

/// One of Pulse's done rows: what happened, and how to take it back when it can be.
struct PulseDone: Equatable, Identifiable {
    /// The Pulse item it came from (`ProjectHealth.Item.id`): that item stays hidden while the row shows.
    let id: String
    let text: String
    let undo: PageUndo?
}

/// What Undo puts back after an action on the project page.
enum PageUndo: Equatable {
    /// Stops and archives an AI Session just started; `restoring` the failed one it replaced (Try Again).
    case takeBack(session: String, restoring: String? = nil)
    /// Makes deleted branches again at their last commits.
    case restore([RestoreBranch])
}

/// A deleted branch and the commit it pointed at, for Undo.
struct RestoreBranch: Hashable {
    /// Core's id of the project's repo (the path), and its short name (the facts').
    let repoID: String
    let repo: String
    let name: String
    let sha: String

    var id: String { "\(repo)/\(name)" }
}

/// A branch of one of the project's repos, by the repo's short name.
struct BranchName: Hashable {
    let repo: String
    let name: String

    var id: String { "\(repo)/\(name)" }
}

/// The timeline's events as loaded so far, newest page last: 7 or 30 days back, in pages from the newest.
struct TimelineState: Equatable {
    var days = 7
    var events: [TimelineEvent] = []
    /// The cursor for the page before `events`; nil when there is none.
    var next: String?
    var loaded = false
    var failed: String?
    /// Columns hidden on the right: 0 shows the newest.
    var offset = 0
}

/// The project page's calls to Core: facts, timeline, starting an AI Session from here, and the ••• menu's changes.
extension ProjectsModel {
    // MARK: Facts

    /// Asks GitHub again through Core (`refresh=1`, at most once a minute per repo); while GitHub is still counting
    /// commits, asks again a few times.
    func refreshFacts(_ project: String, refresh: Bool = true) async {
        guard let core else { return }
        for attempt in 0..<Self.pendingTries {
            let ask = refresh && attempt == 0
            let answer: ProjectFacts
            do {
                answer = try await core.call {
                    try await $0.getProjectFacts(path: .init(id: project), query: .init(refresh: ask)).ok.body.json
                }
            } catch {
                guard !Task.isCancelled else { return }
                showToast(ToastItem("Unable to load the repos' facts from GitHub. \(error.line)", kind: .error))
                return
            }
            keep(answer, of: project)
            guard answer.repos.contains(where: \.pending) else { return }
            try? await Task.sleep(for: .seconds(Self.pendingWait))
        }
    }

    static let pendingTries = 6
    static let pendingWait: Double = 4
    /// How often an open page asks for its facts again, in seconds.
    static let factsEvery: Double = 300

    /// The branches and pull requests of the project's AI Sessions, as one value that changes when any does.
    func branchesKey(of project: String) -> String {
        sessions(of: project).flatMap { $0.branches ?? [] }
            .map { "\($0.repo ?? "")/\($0.name) \($0.prUrl ?? "")" }
            .joined(separator: "\n")
    }

    // MARK: Timeline

    /// Loads the newest page for `days` (7 or 30), replacing what was there.
    func loadTimeline(_ project: String, days: Int) async {
        guard let core else { return }
        do {
            let page = try await core.call {
                try await $0.getProjectTimeline(path: .init(id: project), query: .init(days: days)).ok.body.json
            }
            guard open == project else { return }
            self.page.timeline = TimelineState(days: days, events: page.events, next: page.next, loaded: true)
        } catch {
            guard open == project, !Task.isCancelled else { return }
            self.page.timeline = TimelineState(days: days, loaded: true, failed: "Unable to load the timeline.")
        }
    }

    /// One page further back, when the window has reached the oldest loaded event.
    func loadEarlierTimeline(_ project: String) async {
        let state = page.timeline
        guard let before = state.next, let core else { return }
        let older: Components.Schemas.Timeline
        do {
            older = try await core.call {
                try await $0.getProjectTimeline(
                    path: .init(id: project), query: .init(days: state.days, before: before)
                )
                .ok.body.json
            }
        } catch {
            guard !Task.isCancelled else { return }
            showToast(ToastItem("Unable to load earlier events. \(error.line)", kind: .error))
            return
        }
        guard open == project else { return }
        page.timeline.events = older.events + page.timeline.events
        page.timeline.next = older.next
    }

    // MARK: Starting from here

    /// Why an AI Session can't start in the project now, with what was `picked` beside the box, or nil when it can.
    func startBlocker(_ project: Project, picked: SessionDraft? = nil) -> String? {
        let draft = picked ?? SessionDraft(project: project.id, preset: .stored(defaults))
        guard let runner = draft.runner(in: stores) else { return "Add a machine first: AI Sessions run on one." }
        guard runner.online else { return "\(runner.name) is offline. AI Sessions can start once it's back." }
        // Short: the header's field is narrow, and Open Machines beside it says what to do.
        guard draft.agent(in: stores) != nil else { return "No agent ready on \(runner.name)." }
        return nil
    }

    /// The machine a new AI Session in the project starts on, the one `startBlocker` speaks of; nil before any machine.
    func startMachine(_ project: Project) -> String? {
        SessionDraft(project: project.id, preset: .stored(defaults)).runner(in: stores)?.id
    }

    /// Starts an AI Session in the project, focused where it was started from, and shows it in Overview's Now, where it
    /// is highlighted for a moment. The toast opens it, or takes it back (stops and archives it); a caller that says
    /// its own words (Pulse) passes `toast: false`. The session when it started.
    /// `picked` holds what was chosen beside the box (agent, mode, machine); without one, Settings' defaults.
    @discardableResult
    func start(
        _ prompt: String, focus: StartFocus, in project: Project, picked: SessionDraft? = nil, toast: Bool = true
    ) async -> Session? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        var draft = picked ?? SessionDraft(preset: .stored(defaults))
        draft.project = project.id
        guard !text.isEmpty, !starting, let core, let agent = draft.agent(in: stores) else { return nil }
        starting = true
        defer { starting = false }
        let body = focus.body(project: project.id, agent: agent, runner: draft.pinned(in: stores)?.id, prompt: text)
            .withSettings(defaults).withDefaults(of: draft, in: stores)
        do {
            let session = try await core.call { try await $0.createSession(body: .json(body)).created.body.json }
            stores.sessions.upsert(session)
            SessionAlerts.askOnce()
            if self.open == project.id {
                page.section = .overview
                highlight(session.id)
            }
            let open = openSession
            if toast {
                showToast(
                    ToastItem(
                        "Started “\(session.title)” · \(focus.label(project))",
                        action: .undo { [weak self] in Task { await self?.takeBack(session.id) } },
                        secondary: .custom("Open") { open(session.id) }))
            }
            return session
        } catch {
            showToast(ToastItem(error.line, kind: .error))
            return nil
        }
    }

    /// Highlights a new row in Now for `freshFor` seconds (C7).
    func highlight(_ session: String) {
        page.fresh = session
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.freshFor))
            if self?.page.fresh == session { self?.page.fresh = nil }
        }
    }

    static let freshFor: Double = 2.4

    /// Loads a working session's thread once, so its Now row can say the step it is on; live events keep it current.
    func openThread(_ id: String) async {
        guard let core else { return }
        try? await stores.histories.open(id, using: core)
    }

    /// Undo on the start toast: stops the session just started and archives it (Find still finds it). After Try Again
    /// the failed one it replaced comes back.
    func takeBack(_ session: String, restoring failed: String? = nil) async {
        await send { core throws(CoreError) in
            _ = try await core.call { try await $0.cancelSession(path: .init(id: session)).accepted }
            try await archive(session, true, on: core)
            if let failed { try await archive(failed, false, on: core) }
        }
    }

    /// Reviewed: puts a session away, off "Ready to review" (Find still finds it), with Undo. Nothing ever left that
    /// list but by the session's own ••• menu, so it grew to ten (2027-01-01 walk).
    func archive(_ session: String) async {
        let done = await send { core throws(CoreError) in try await archive(session, true, on: core) }
        guard done else { return }
        showToast(
            ToastItem(
                "AI Session archived", help: "Find still finds it",
                action: .undo { [weak self] in
                    Task {
                        _ = await self?.send { core throws(CoreError) in
                            try await self?.archive(session, false, on: core)
                        }
                    }
                }))
    }

    /// Puts a session away, or brings it back.
    func archive(_ session: String, _ archived: Bool, on core: CoreConnection) async throws(CoreError) {
        let updated = try await core.call {
            try await $0.updateSession(path: .init(id: session), body: .json(.init(archived: archived))).ok.body.json
        }
        stores.sessions.upsert(updated)
    }

    // MARK: The ••• menu

    func rename(_ project: String, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        await send { core throws(CoreError) in
            let updated = try await core.call {
                try await $0.updateProject(path: .init(id: project), body: .json(.init(name: name))).ok.body.json
            }
            stores.projects.upsert(updated)
        }
    }

    /// Opens the repo picker to add repos to the open project.
    func startAddRepo(_ project: Project) {
        problem = nil
        var draft = NewProjectDraft()
        draft.addingTo = project.id
        draft.taken = Set(project.repoList.map { Project.fullName($0.repoUrl).lowercased() })
        self.draft = draft
        Task { await loadRepos() }
    }

    /// Adds the picked repos, one call each; stops at the first refusal. Those added before it leave the picks, and the
    /// sheet says which were added and why the next one wasn't.
    func addRepos() async {
        guard let draft, let project = draft.addingTo, !draft.picks.isEmpty, !creating, let core else { return }
        creating = true
        problem = nil
        defer { creating = false }
        var added: [String] = []
        for pick in draft.picks {
            let branch = pick.branch.trimmingCharacters(in: .whitespaces)
            let body = Components.Schemas.NewProjectRepo(url: pick.url, defaultBranch: branch.isEmpty ? nil : branch)
            do {
                _ = try await core.call {
                    try await $0.addProjectRepo(path: .init(id: project), body: .json(body)).created
                }
                added.append(pick.fullName)
            } catch {
                let why: String
                if case .invalid(let message, let fields) = error {
                    why = fields.values.first?.first ?? message
                } else {
                    why = error.line
                }
                self.draft?.drop(added)
                problem = NewProjectDraft.partlyAdded(added, failed: pick.fullName, why: why)
                if !added.isEmpty { await refreshFacts(project, refresh: false) }
                return
            }
        }
        self.draft = nil
        showToast(ToastItem("Added \(NewProjectDraft.list(added))"))
        await refreshFacts(project, refresh: false)
    }

    func deleteProject(_ project: Project) async {
        let deleted = await send { core throws(CoreError) in
            _ = try await core.call { try await $0.deleteProject(path: .init(id: project.id)).noContent }
        }
        guard deleted else { return }
        open = nil
        stores.projects.remove(project.id)
        showToast(ToastItem("Deleted \(project.name). Its AI Sessions are kept."))
    }
}

extension CoreStores {
    /// The last message a session was given, from its thread once loaded, else the prompt it started with; for Try Again.
    func lastPrompt(of id: String) -> String? {
        let last = (histories[id]?.items ?? []).reversed().lazy.compactMap { item -> String? in
            if case .user(let text) = item.content { text } else { nil }
        }.first
        guard let text = last ?? sessions[id]?.prompt, !text.isEmpty else { return nil }
        return text
    }

    /// Whether that message went out with images or files: its thread names them, or its words are the line
    /// attachments go out under alone. They aren't kept once sent, so it can't be tried again as it was.
    func lastPromptCarriedAttachments(of id: String) -> Bool {
        let history = histories[id]
        let last = history?.items.last { if case .user = $0.content { true } else { false } }
        let named = last.flatMap { history?.attachments[$0.id] } ?? []
        return !named.isEmpty || lastPrompt(of: id).map(Attachment.isCaption) == true
    }
}
