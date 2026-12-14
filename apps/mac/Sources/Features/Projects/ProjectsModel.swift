import AinkradKit
import AinkradUI
import Foundation
import Observation

/// What Projects shows: the gallery's search, each project's facts (loaded once, kept here, never per render), the open
/// project, and New Project while it is open. The projects and sessions come from the shared `CoreStores`.
@MainActor @Observable
final class ProjectsModel {
    let stores: CoreStores
    private let connection: @MainActor () -> CoreConnection?

    var query = ""
    /// The project whose page is open; nil shows the gallery. Opening one starts on its Overview.
    var open: String? {
        didSet { if open != oldValue { page = ProjectPageState() } }
    }
    /// What the open project's page shows: its section, the timeline, the branches picked for deletion.
    var page = ProjectPageState()
    /// An AI Session is being started from the page.
    var starting = false
    /// Reconnect GitHub…'s sheet, while it is open.
    var signIn: GitHubSignIn?
    /// New Project, while its sheet is open.
    var draft: NewProjectDraft?
    /// The repos the GitHub login can reach, for the sheet.
    private(set) var repos = RepoList.loading
    /// What GitHub's search found for a typed search, beyond the repos listed (Core lists only the 100 pushed last).
    private(set) var searched: (query: String, repos: [GitHubRepo]) = ("", [])
    var creating = false
    /// Why Create Project failed, shown above its buttons.
    var problem: String?
    /// Each project's facts as GitHub last told Core; missing while they load.
    private(set) var facts: [String: FactsSummary] = [:]
    /// The same facts per repo, for the project's page.
    var repoFacts: [String: ProjectFacts] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    /// A card's facts failed to load and a toast said so: one toast for the gallery, not one per card.
    @ObservationIgnored private var toldFactsFailed = false
    @ObservationIgnored var showToast: (ToastItem) -> Void = { _ in }
    /// Opens an AI Session in its own window.
    @ObservationIgnored var openSession: (String) -> Void = { _ in }
    /// The shell's last New Project request this screen answered.
    @ObservationIgnored private var answeredNewProject = 0

    enum RepoList: Equatable {
        case loading
        case loaded([GitHubRepo])
        /// Core holds no GitHub login, or GitHub no longer accepts it.
        case signedOut
        case failed(String)
    }

    /// Where Settings' project defaults are read (Settings → Projects); tests pass their own.
    @ObservationIgnored let defaults: UserDefaults

    init(
        stores: CoreStores, defaults: UserDefaults = .standard, connection: @escaping @MainActor () -> CoreConnection?
    ) {
        self.stores = stores
        self.defaults = defaults
        self.connection = connection
    }

    /// The paired Core, for the page's calls (`ProjectsModel+Page`).
    var core: CoreConnection? { connection() }

    /// One call to Core whose failure only needs saying: an error toast with Core's words. False when it failed or no
    /// Core is paired, so a caller can skip what follows.
    @discardableResult
    func send(_ request: (CoreConnection) async throws(CoreError) -> Void) async -> Bool {
        guard let core else { return false }
        do {
            try await request(core)
            return true
        } catch {
            showToast(ToastItem(error.line, kind: .error))
            return false
        }
    }

    // MARK: The gallery

    /// Projects whose name or repos match the search, by name.
    var shown: [Project] { stores.projects.records.filter { query.isEmpty || $0.matches(query) } }

    /// A project's place among all projects, oldest first, which picks its picture (the mockup: neighbours never share a
    /// colour). By creation, so renaming or adding a project never repaints another, and a new one takes the next slot.
    func slot(of project: String) -> Int? {
        Self.slot(of: project, in: stores.projects.records)
    }

    static func slot(of project: String, in all: [Project]) -> Int? {
        all.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }.firstIndex { $0.id == project }
    }

    func sessions(of project: String) -> [Session] { stores.sessions.records.filter { $0.projectId == project } }

    func runner(of project: Project) -> Runner? { project.runnerId.flatMap { stores.runners[$0] } }

    /// Asks Core for a project's facts once per launch; a card shows without them meanwhile.
    func loadFacts(_ project: String) async {
        guard !asked.contains(project), let core = connection() else { return }
        asked.insert(project)
        do {
            let answer = try await core.call { try await $0.getProjectFacts(path: .init(id: project)).ok.body.json }
            keep(answer, of: project)
            toldFactsFailed = false
        } catch {
            // ponytail: a failed load stays missing until the card shows again; retry on reconnect if it matters.
            asked.remove(project)
            // A load cancelled by leaving the page (or switching windows) is not a failure: say nothing.
            guard !Task.isCancelled, !toldFactsFailed else { return }
            toldFactsFailed = true
            showToast(ToastItem("Unable to load the projects' facts from GitHub. \(error.line)", kind: .error))
        }
    }

    func keep(_ answer: ProjectFacts, of project: String) {
        facts[project] = FactsSummary(answer)
        repoFacts[project] = answer
    }

    // MARK: New Project

    /// Answers the shell's New Project… (the menu, the launcher, the button) once per request.
    func answerNewProject(_ request: Int) {
        guard request != answeredNewProject else { return }
        answeredNewProject = request
        if request > 0 { startNew() }
    }

    func startNew() {
        open = nil
        problem = nil
        var draft = NewProjectDraft()
        // Settings → Projects: the machine and base branch New Project fills in.
        let preferred = stores.runners[Prefs.projectMachine.read(defaults)]
        draft.runnerID =
            (preferred ?? stores.runners.records.first(where: \.online) ?? stores.runners.records.first)?.id
        draft.preferredBase = Prefs.baseBranch.read(defaults)
        draft.used = Set(
            stores.projects.records.flatMap { $0.repoList.map { Project.fullName($0.repoUrl).lowercased() } })
        self.draft = draft
        Task { await loadRepos() }
    }

    func loadRepos() async {
        guard let core = connection() else {
            repos = .failed("Connect to your Core first.")
            return
        }
        repos = .loading
        do {
            let list = try await core.call { try await $0.listGithubRepos().ok.body.json }
            repos = .loaded(list)
        } catch .conflict(_), .unexpected(status: 409) {
            repos = .signedOut
        } catch .unexpected(status: 502) {
            repos = .failed("GitHub didn't answer. Try again in a moment.")
        } catch {
            repos = .failed("Unable to reach your Core. Check that it is running.")
        }
    }

    /// Asks GitHub's search for a typed search of 2 characters or more, after the field has rested ~300 ms (the caller's
    /// task is cancelled by the next keystroke). A failed search keeps the listed repos only; nothing to say.
    func searchGitHub(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2, case .search = NewProjectDraft.read(text) else { return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, let core = connection(),
            let found = try? await core.call({ try await $0.listGithubRepos(query: .init(q: text)).ok.body.json }),
            draft?.query.trimmingCharacters(in: .whitespacesAndNewlines) == text
        else { return }
        searched = (text, found)
    }

    /// The repos a search shows: the listed ones that match, then what GitHub's search found for the same words.
    func hits(_ draft: NewProjectDraft, owners: [String]) -> [GitHubRepo] {
        guard case .loaded(let all) = repos else { return [] }
        let remote = searched.query == draft.query.trimmingCharacters(in: .whitespacesAndNewlines) ? searched.repos : []
        // Settings → Projects → Owners in New Project: only theirs, when any are set.
        return OwnerFilter.filter(
            NewProjectDraft.merge(draft.matches(all), remote), owners: owners, fullName: \.fullName)
    }

    /// Loads each picked repo's branches once, when the second step opens; a repo keeps its default branch meanwhile.
    func loadBranches() async {
        guard let names = draft?.branchesToLoad, !names.isEmpty else { return }
        for name in names { draft?.keep(.loading, of: name) }
        await withTaskGroup(of: Void.self) { group in
            for name in names { group.addTask { await self.loadBranches(of: name) } }
        }
    }

    private func loadBranches(of fullName: String) async {
        let parts = fullName.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let core = connection() else {
            draft?.keep(.failed("Connect to your Core to pick a branch."), of: fullName)
            return
        }
        let list: NewProjectDraft.BranchList
        do {
            let answer = try await core.call {
                try await $0.listGithubBranches(path: .init(owner: parts[0], repo: parts[1])).ok.body.json
            }
            list = .loaded(default: answer.defaultBranch, names: answer.branches.map(\.name))
        } catch .notFound(let message) {
            list = .failed(message)
        } catch .conflict(_), .unexpected(status: 409) {
            list = .failed("Log in to GitHub on your Core to pick another branch.")
        } catch {
            list = .failed("Unable to load the branches. Check that your Core is running.")
        }
        draft?.keep(list, of: fullName)
    }

    /// Creates the project, then opens it.
    func create() async {
        guard let draft, draft.canCreate, !creating, let core = connection() else { return }
        creating = true
        problem = nil
        defer { creating = false }
        let body = draft.request
        do {
            let project = try await core.call { try await $0.createProject(body: .json(body)).created.body.json }
            stores.projects.upsert(project)
            self.draft = nil
            open = project.id
            let count = project.repoList.count
            showToast(ToastItem("Created \(project.name) with \(count == 1 ? "1 repo" : "\(count) repos")"))
        } catch .invalid(let message, let fields) {
            problem = fields.values.first?.first ?? message
        } catch {
            problem = "Unable to create the project. Check that your Core is running, then try again."
        }
    }
}
