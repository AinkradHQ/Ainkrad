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
            guard
                let answer = try? await core.call({
                    try await $0.getProjectFacts(path: .init(id: project), query: .init(refresh: ask)).ok.body.json
                })
            else { return }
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
        guard
            let older = try? await core.call({
                try await $0.getProjectTimeline(
                    path: .init(id: project), query: .init(days: state.days, before: before)
                )
                .ok.body.json
            }), open == project
        else { return }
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

    /// Starts an AI Session in the project, focused where it was started from. True when it started.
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
            let open = openSession
            showToast(
                ToastItem(
                    "Started “\(session.title)” · \(focus.label(project))", action: .custom("Open") { open(session.id) }
                ))
            return true
        } catch {
            showToast(ToastItem(error.line, kind: .error))
            return false
        }
    }

    // MARK: Branches

    /// Deletes the picked stale branches on GitHub, repo by repo, then reads the facts again.
    func deleteBranches(_ branches: [StaleBranch], in project: String) async {
        guard let core, !branches.isEmpty else { return }
        var deleted = 0
        var problem: String?
        for (repo, names) in Dictionary(grouping: branches, by: \.repo) {
            let body = Operations.DeleteProjectRepoBranches.Input.Body.JsonPayload(names: names.map(\.name))
            do {
                let answer = try await core.call {
                    try await $0.deleteProjectRepoBranches(path: .init(id: project, repo: repo), body: .json(body)).ok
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
        await refreshFacts(project)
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
        self.draft = draft
        Task { await loadRepos() }
    }

    /// Adds the picked repos, one call each; stops at the first refusal and says why.
    func addRepos() async {
        guard let draft, let project = draft.addingTo, !draft.picks.isEmpty, !creating, let core else { return }
        creating = true
        problem = nil
        defer { creating = false }
        for pick in draft.picks {
            let branch = pick.branch.trimmingCharacters(in: .whitespaces)
            let body = Components.Schemas.NewProjectRepo(url: pick.url, defaultBranch: branch.isEmpty ? nil : branch)
            do {
                _ = try await core.call {
                    try await $0.addProjectRepo(path: .init(id: project), body: .json(body)).created
                }
            } catch .invalid(let message, let fields) {
                problem = fields.values.first?.first ?? message
                return
            } catch {
                problem = error.line
                return
            }
        }
        self.draft = nil
        let count = draft.picks.count
        showToast(ToastItem(count == 1 ? "Added \(draft.picks[0].fullName)" : "Added \(count) repos"))
        await refreshFacts(project, refresh: false)
    }

    func removeRepo(_ repo: String, from project: String) async {
        guard let core else { return }
        do {
            _ = try await core.call { try await $0.removeProjectRepo(path: .init(id: project, repo: repo)).noContent }
            showToast(ToastItem("Removed \(repo). Its branches and pull requests stay on GitHub."))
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
