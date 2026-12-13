import AinkradKit
import AinkradUI
import Foundation

/// The open project's page, as the person left it: the section, the timeline loaded so far and where it is scrolled to,
/// and the stale branches picked for deletion.
struct ProjectPageState: Equatable {
    var section = ProjectSection.overview
    var timeline = TimelineState()
    var picked: Set<String> = []
    /// What the header's field starts from: the project, or a repo picked in Repos.
    var focus = StartFocus.project
    /// The pull request or branch row whose own field is open under it.
    var inline: StartFocus?
    /// Delete Branches… is asking.
    var confirmingDelete = false
    /// The header field asks for the cursor (a repo's "Start from here").
    var focusRequest = 0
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
            guard open == project else { return }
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
            showToast(ToastItem("Unable to load earlier events. \(error.line)", kind: .error))
            return
        }
        guard open == project else { return }
        page.timeline.events = older.events + page.timeline.events
        page.timeline.next = older.next
    }

    // MARK: Starting from here

    /// Why an AI Session can't start in the project now, or nil when it can.
    func startBlocker(_ project: Project) -> String? {
        let draft = SessionDraft(project: project.id)
        guard let runner = draft.runner(in: stores) else { return "Add a machine first: AI Sessions run on one." }
        guard runner.online else { return "\(runner.name) is offline. AI Sessions can start once it's back." }
        guard draft.agent(in: stores) != nil else { return "\(runner.name) has no agent ready. Set one up there." }
        return nil
    }

    /// Starts an AI Session in the project, focused where it was started from, and shows it in Overview's Now. The toast
    /// opens it, or takes it back (stops and archives it). True when it started.
    @discardableResult
    func start(_ prompt: String, focus: StartFocus, in project: Project) async -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = SessionDraft(project: project.id)
        guard !text.isEmpty, !starting, let core, let agent = draft.agent(in: stores) else { return false }
        starting = true
        defer { starting = false }
        let body = focus.body(project: project.id, agent: agent, runner: draft.runner(in: stores)?.id, prompt: text)
        do {
            let session = try await core.call { try await $0.createSession(body: .json(body)).created.body.json }
            stores.sessions.upsert(session)
            if self.open == project.id { page.section = .overview }
            let open = openSession
            showToast(
                ToastItem(
                    "Started “\(session.title)” · \(focus.label(project))",
                    action: .undo { [weak self] in Task { await self?.takeBack(session.id) } },
                    secondary: .custom("Open") { open(session.id) }))
            return true
        } catch {
            showToast(ToastItem(error.line, kind: .error))
            return false
        }
    }

    /// Loads a working session's thread once, so its Now row can say the step it is on; live events keep it current.
    func openThread(_ id: String) async {
        guard let core else { return }
        try? await stores.histories.open(id, using: core)
    }

    /// Undo on the start toast: stops the session just started and archives it (Find still finds it).
    func takeBack(_ session: String) async {
        guard let core else { return }
        do {
            _ = try await core.call { try await $0.cancelSession(path: .init(id: session)).accepted }
            let archived = try await core.call {
                try await $0.updateSession(path: .init(id: session), body: .json(.init(archived: true))).ok.body.json
            }
            stores.sessions.upsert(archived)
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
    }

    /// Pulse's Try Again on a failed AI Session: a new one with the same agent, machine and last message (as AI Sessions'
    /// Try Again does); the toast opens it.
    func tryAgain(_ id: String) async {
        guard let session = stores.sessions[id], let core, !starting else { return }
        guard let text = stores.lastPrompt(of: id) else {
            openSession(id)
            return
        }
        starting = true
        defer { starting = false }
        let body = Operations.CreateSession.Input.Body.JsonPayload(
            projectId: session.projectId, agent: session.agent, prompt: text, runnerId: session.runnerId)
        do {
            let again = try await core.call { try await $0.createSession(body: .json(body)).created.body.json }
            stores.sessions.upsert(again)
            let open = openSession
            showToast(ToastItem("Trying “\(session.title)” again", action: .custom("Open") { open(again.id) }))
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
    }

    // MARK: Branches

    /// Deletes the picked stale branches on GitHub, repo by repo, then reads the facts again. Core names a repo by its id
    /// in the path; the facts name it by its short name.
    func deleteBranches(_ branches: [StaleBranch], in project: Project) async {
        guard let core, !branches.isEmpty else { return }
        var deleted = 0
        var problem: String?
        for (repo, names) in Dictionary(grouping: branches, by: \.repo) {
            let body = Operations.DeleteProjectRepoBranches.Input.Body.JsonPayload(names: names.map(\.name))
            guard let id = project.repoList.first(where: { $0.name == repo })?.id else { continue }
            do {
                let answer = try await core.call {
                    try await $0.deleteProjectRepoBranches(path: .init(id: project.id, repo: id), body: .json(body)).ok
                        .body.json
                }
                deleted += answer.deleted.count
            } catch {
                problem = error.line
            }
        }
        page.picked = []
        if let problem {
            showToast(ToastItem(problem, kind: .error))
        } else {
            showToast(ToastItem(deleted == 1 ? "Deleted 1 branch" : "Deleted \(deleted) branches"))
        }
        await refreshFacts(project.id)
    }

    // MARK: The ••• menu

    func rename(_ project: String, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let core else { return }
        do {
            let updated = try await core.call {
                try await $0.updateProject(path: .init(id: project), body: .json(.init(name: name))).ok.body.json
            }
            stores.projects.upsert(updated)
        } catch {
            showToast(ToastItem(error.line, kind: .error))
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

    /// Removes a repo by its id (Core's path); a refusal (409: a session is working) says why.
    func removeRepo(_ repo: Components.Schemas.ProjectRepo, from project: String) async {
        guard let core else { return }
        do {
            _ = try await core.call {
                try await $0.removeProjectRepo(path: .init(id: project, repo: repo.id)).noContent
            }
            showToast(ToastItem("Removed \(repo.name). Its branches and pull requests stay on GitHub."))
            await refreshFacts(project, refresh: false)
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
    }

    func deleteProject(_ project: Project) async {
        guard let core else { return }
        do {
            _ = try await core.call { try await $0.deleteProject(path: .init(id: project.id)).noContent }
            open = nil
            stores.projects.remove(project.id)
            showToast(ToastItem("Deleted \(project.name). Its AI Sessions are kept."))
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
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
}
