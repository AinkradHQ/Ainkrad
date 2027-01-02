import AinkradKit
import AinkradUI
import Foundation

/// The project page's actions that can be taken back (Ahmed, 2026-12-12, the mockup's `pulseDone`, `removeRepo`,
/// `delBranch`): Pulse's done rows and their Undo, deleting branches and making them again, removing a repo and adding
/// it back, Try Again, and signing Core in to GitHub again.
extension ProjectsModel {
    // MARK: Pulse's done rows

    /// Pulse's item became a done row: it says what happened, with Undo when it can be taken back, and a toast says the
    /// same (⌘Z undoes it too). `open` adds an Open button for a session it started.
    func pulseDone(_ id: String, _ text: String, undo: PageUndo?, open session: String? = nil) {
        page.done.removeAll { $0.id == id }
        page.done.append(PulseDone(id: id, text: text, undo: undo))
        let open = openSession
        let project = self.open
        showToast(
            ToastItem(
                text, action: undo.map { _ in .undo { [weak self] in self?.undoDone(id, in: project) } },
                secondary: session.map { id in .custom("Open") { open(id) } }))
    }

    /// Undo on a done row (or its toast): the row goes, its item comes back, and what was done is taken back. The toast
    /// names its project: once another project is open (its own done rows may share the id) its Undo does nothing.
    func undoDone(_ id: String, in project: String? = nil) {
        guard project == nil || project == open, let index = page.done.firstIndex(where: { $0.id == id }) else {
            return
        }
        let done = page.done.remove(at: index)
        guard let undo = done.undo, let project = open else { return }
        Task { await run(undo, in: project) }
    }

    func run(_ undo: PageUndo, in project: String) async {
        switch undo {
        case .takeBack(let session, let failed): await takeBack(session, restoring: failed)
        case .restore(let branches): await restore(branches, in: project)
        }
    }

    /// Pulse's Start a Review Session: a session that reviews the pull request; Undo stops and archives it.
    func startReview(repo: String, number: Int, branch: String, item: String, in project: Project) async {
        let prompt = "Review pull request #\(number) in \(repo): read the changes and list what should change."
        guard
            let session = await start(
                prompt, focus: StartFocus(repo: repo, branch: branch, pr: number), in: project, toast: false)
        else { return }
        pulseDone(
            item, "Started a review of #\(number) in \(repo)", undo: .takeBack(session: session.id), open: session.id)
    }

    /// Pulse's Try Again on a failed AI Session: a new one with the same agent, machine and last message (as AI
    /// Sessions' Try Again does), and the failed one is put away: its card stayed with its Try Again button while the
    /// retry ran, and the week counted both (2027-01-01 walk). Undo stops and archives the new one and brings it back.
    /// Once the new one started it is said done, also when the failed one couldn't be put away: a second Try Again
    /// would start it twice.
    func tryAgain(_ id: String, item: String) async {
        guard let session = stores.sessions[id], let core, !starting else { return }
        // Busy from here on: loading the thread waits, and a second click must not start a second one.
        starting = true
        defer { starting = false }
        // Its thread says what its last message carried; Pulse loads a thread only for a working session.
        await openThread(id)
        // Nothing to send again, or not as it was (its images and files aren't kept): its own page says so.
        guard let text = stores.lastPrompt(of: id), !stores.lastPromptCarriedAttachments(of: id) else {
            openSession(id)
            return
        }
        let body = Operations.CreateSession.Input.Body.JsonPayload.again(
            session, text, defaults: defaults, in: stores)
        do {
            let again = try await core.call { try await $0.createSession(body: .json(body)).created.body.json }
            stores.sessions.upsert(again)
            highlight(again.id)
            var words = "Trying “\(session.title)” again"
            var putAway: String?
            do {
                try await archive(id, true, on: core)
                putAway = id
            } catch {
                words += ". The old AI Session wasn’t put away: \(error.line)"
            }
            pulseDone(item, words, undo: .takeBack(session: again.id, restoring: putAway), open: again.id)
        } catch {
            showToast(ToastItem(error.line, kind: .error))
        }
    }

    // MARK: Branches

    /// Deletes branches on GitHub, repo by repo, and hides them at once. Core names a repo by its id in the path; the
    /// facts by its short name. The toast offers Undo when GitHub said each branch's last commit.
    func deleteBranches(_ branches: [BranchName], in project: Project) async {
        guard let core, !branches.isEmpty else { return }
        page.gone.formUnion(branches.map(\.id))
        var deleted: [BranchName] = []
        var restore: [RestoreBranch] = []
        var problem: String?
        for (repo, names) in Dictionary(grouping: branches, by: \.repo).sorted(by: { $0.key < $1.key }) {
            guard let id = project.repoList.first(where: { $0.name == repo })?.id else { continue }
            let body = Operations.DeleteProjectRepoBranches.Input.Body.JsonPayload(names: names.map(\.name))
            do {
                let answer = try await core.call {
                    try await $0.deleteProjectRepoBranches(path: .init(id: project.id, repo: id), body: .json(body)).ok
                        .body.json
                }
                deleted += answer.deleted.map { BranchName(repo: repo, name: $0) }
                let shas = answer.shas?.additionalProperties ?? [:]
                restore += answer.deleted.compactMap { name in
                    shas[name].map { RestoreBranch(repoID: id, repo: repo, name: name, sha: $0) }
                }
            } catch {
                problem = error.line
            }
        }
        page.picked = []
        // What wasn't deleted shows again.
        page.gone.subtract(Set(branches.map(\.id)).subtracting(deleted.map(\.id)))
        if let problem { showToast(ToastItem(problem, kind: .error)) }
        if !deleted.isEmpty {
            // Undo only when every deleted branch can come back: half an undo would surprise.
            let undo = restore.count == deleted.count ? PageUndo.restore(restore) : nil
            if problem == nil {
                showToast(
                    ToastItem(
                        Self.deletedWords(deleted),
                        action: undo.map { u in .undo { [weak self] in Task { await self?.run(u, in: project.id) } } }
                    ))
            }
        }
        await refreshFacts(project.id)
    }

    /// "Deleted feat/old in api", "Deleted 3 branches".
    static func deletedWords(_ deleted: [BranchName]) -> String {
        if deleted.count == 1, let one = deleted.first { return "Deleted \(one.name) in \(one.repo)" }
        return "Deleted \(deleted.count) branches"
    }

    /// Makes deleted branches again at their last commits, then reads the facts again.
    func restore(_ branches: [RestoreBranch], in project: String) async {
        guard let core else { return }
        var problem: String?
        for branch in branches {
            do {
                _ = try await core.call {
                    try await $0.createProjectRepoBranch(
                        path: .init(id: project, repo: branch.repoID),
                        body: .json(.init(name: branch.name, sha: branch.sha))
                    ).created
                }
                page.gone.remove(branch.id)
            } catch {
                problem = error.line
            }
        }
        if let problem { showToast(ToastItem(problem, kind: .error)) }
        await refreshFacts(project)
    }

    // MARK: Repos

    /// Removes a repo by its id (Core's path); a refusal (409: a session is working) says why. Undo adds it back with
    /// the same address, name and default branch.
    func removeRepo(_ repo: Components.Schemas.ProjectRepo, from project: String) async {
        let removed = await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.removeProjectRepo(path: .init(id: project, repo: repo.id)).noContent
            }
        }
        guard removed else { return }
        showToast(
            ToastItem(
                "Removed \(repo.name). Its branches and pull requests stay on GitHub.",
                action: .undo { [weak self] in Task { await self?.addBack(repo, to: project) } }))
        await refreshFacts(project, refresh: false)
    }

    /// Makes the first commit of a repo nobody pushed to (a README on its default branch), so AI Sessions and terminals
    /// can start there. Says whether it was made.
    @discardableResult
    func createFirstCommit(in repo: Components.Schemas.ProjectRepo, of project: String) async -> Bool {
        let made = await send { core throws(CoreError) in
            _ = try await core.call {
                try await $0.createProjectRepoFirstCommit(path: .init(id: project, repo: repo.id)).noContent
            }
        }
        guard made else { return false }
        showToast(ToastItem("\(repo.name) has its first commit: a README on its default branch."))
        await refreshFacts(project)
        return true
    }

    func addBack(_ repo: Components.Schemas.ProjectRepo, to project: String) async {
        let body = Components.Schemas.NewProjectRepo(
            url: repo.repoUrl, name: repo.name, defaultBranch: repo.defaultBranch,
            baseBranch: repo.baseBranch)
        let added = await send { core throws(CoreError) in
            _ = try await core.call { try await $0.addProjectRepo(path: .init(id: project), body: .json(body)).created }
        }
        if added { await refreshFacts(project, refresh: false) }
    }

    // MARK: Settings

    // MARK: GitHub sign-in

    /// Reconnect GitHub…: asks Core for GitHub's device code and shows it; Core waits for GitHub and says how it went
    /// as an event (`heard`).
    func signInToGitHub() async {
        guard let core else {
            signIn = .failed("Connect to your Core first.")
            return
        }
        signIn = .starting
        do {
            let code = try await core.call { try await $0.startGithubLogin().ok.body.json }
            guard signIn == .starting else { return }
            signIn = .code(code.userCode, URL(string: code.verificationUri))
        } catch .unexpected(status: 502) {
            signIn = .failed("GitHub gave no code. Device login must be turned on for Core's GitHub app.")
        } catch {
            signIn = .failed(error.line)
        }
    }

    /// The events no store keeps: GitHub's login, while the sign-in sheet waits for it.
    func heard(_ event: Event) {
        guard signIn != nil else { return }
        switch event.kind {
        case "github.logged_in":
            signIn = nil
            Task { await reconnected() }
        case "github.login_failed":
            let reason = (try? event.data(as: LoginFailed.self))?.reason
            signIn = .failed(reason ?? "GitHub didn't accept the sign-in. Try again.")
        default: break
        }
    }

    private struct LoginFailed: Decodable { let reason: String? }

    /// After a sign-in, the open project's facts are asked for again; each repo Core can fetch again becomes a done row.
    func reconnected() async {
        guard let project = open else {
            showToast(ToastItem("Signed in to GitHub."))
            return
        }
        let before = Set((repoFacts[project]?.repos ?? []).filter { $0.fetchState == .cantFetch }.map(\.repo))
        await refreshFacts(project)
        let fixed = (repoFacts[project]?.repos ?? []).filter { before.contains($0.repo) && $0.fetchState == .ok }
        if fixed.isEmpty { showToast(ToastItem("Signed in to GitHub.")) }
        for repo in fixed {
            pulseDone("fetch:\(repo.repo)", "Reconnected. Core can fetch \(repo.repo) again.", undo: nil)
        }
    }
}

/// The GitHub sign-in sheet's state.
enum GitHubSignIn: Equatable {
    case starting
    /// The code to type at GitHub, and where.
    case code(String, URL?)
    case failed(String)
}
