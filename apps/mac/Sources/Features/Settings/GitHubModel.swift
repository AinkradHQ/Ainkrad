import AinkradKit
import AinkradUI
import Foundation
import Observation

/// Settings' GitHub (contracts C7): the connections in priority order (the shared store keeps them live), the GitHub
/// sheet, logging out with Undo and moving.
@MainActor @Observable
final class GitHubModel {
    /// GitHub's state, as Projects and Logins say it: not asked yet, none ready, or the first ready account.
    enum State: Equatable {
        case unknown, signedOut
        case signedIn(String)
    }

    /// The GitHub sheet: asking for a code, the code to type, done, or why not.
    enum SheetStep: Equatable {
        case starting
        case code(String, URL?)
        case done(String)
        case failed(String)
    }

    /// The GitHub sheet, while open.
    var gitHubSheet: SheetStep?
    /// The sheet adds another connection (Add Connection…) rather than the first.
    private(set) var addingConnection = false
    let removals: PendingRemovals
    @ObservationIgnored private let context: SettingsContext

    /// GitHub's row while it has no connection.
    static let emptyRow = "github"

    init(context: SettingsContext) {
        self.context = context
        removals = PendingRemovals(context: context)
    }

    private var stores: CoreStores { context.stores }

    /// The connections still shown (one logged out waits out its Undo hidden), first tried first.
    var shownConnections: [GitHubConnection] { stores.github.records.filter { !removals.leaving.contains($0.id) } }

    /// Logged in while any connection is ready.
    var gitHubState: State {
        guard stores.github.loaded else { return .unknown }
        return shownConnections.first(where: \.ready).map { .signedIn($0.login) } ?? .signedOut
    }

    /// The first ready connection's login, while there is one.
    var signedInLogin: String? {
        guard case .signedIn(let login) = gitHubState else { return nil }
        return login
    }

    /// Each time Settings show, GitHub is asked again for each connection's owners and repo count.
    func refresh() async {
        guard let core = context.core,
            let list = try? await core.call({
                try await $0.listGithubConnections(query: .init(refresh: true)).ok.body.json
            })
        else { return }
        stores.github.load(list)
    }

    /// The shared store keeps the connections; here the row flashes and the sheet says how it went.
    func heard(_ event: Event) {
        switch event.kind {
        case "github.logged_in":
            let login = (try? event.data(as: GitHubConnection.self))?.login ?? "GitHub"
            removals.keep(event.subject)
            if gitHubSheet != nil { gitHubSheet = .done(login) }
        case "github.updated", "github.deleted":
            context.flash.mark(event.subject)
        case "github.login_failed":
            let failed = try? event.data(as: GitHubLoginFailed.self)
            // With an id, a stored connection's token was refused (it shows Expired); without, the login in the sheet.
            if let id = failed?.id {
                context.flash.mark(id)
            } else if gitHubSheet != nil {
                gitHubSheet = .failed(failed?.reason ?? "GitHub didn't accept the login.")
            }
        default: break
        }
    }

    /// Log In… on GitHub: Core asks GitHub for a device code; the result comes as an event (`heard`).
    func logIn(adding: Bool = false) async {
        addingConnection = adding && !shownConnections.isEmpty
        guard let core = context.core else {
            gitHubSheet = .failed(LoginLaunchError.notConnected.message)
            return
        }
        gitHubSheet = .starting
        do {
            let code = try await core.call { try await $0.startGithubLogin().ok.body.json }
            guard gitHubSheet == .starting else { return }
            gitHubSheet = .code(code.userCode, URL(string: code.verificationUri))
        } catch .unexpected(status: 502) {
            gitHubSheet = .failed("GitHub gave no code. Device login must be turned on for Core's GitHub app.")
        } catch {
            gitHubSheet = .failed(error.line)
        }
    }

    /// Cancel on the sheet: it closes, and Core stops polling GitHub (`DELETE /github/login`), so a code approved
    /// later adds nothing. A sheet that finished has nothing to cancel.
    func cancel() {
        let step = gitHubSheet
        gitHubSheet = nil
        guard let core = context.core, step != nil else { return }
        if case .done = step { return }
        Task { _ = try? await core.call { try await $0.cancelGithubLogin().noContent } }
    }

    /// Log Out of a connection (confirmed), with Undo.
    func logOut(_ connection: GitHubConnection) {
        removals.remove(connection.id, words: "Logged out of @\(connection.login)") { [stores] core throws(CoreError) in
            _ = try await core.call { try await $0.deleteGithubConnection(path: .init(id: connection.id)).noContent }
            stores.github.remove(connection.id)
        }
    }

    /// Move Up, Move Down or a drag (`PATCH /github/{id}`).
    func move(_ connection: GitHubConnection, to index: Int) {
        movePriority(
            connection, to: index, in: shownConnections, store: stores.github, context: context, priority: \.priority
        ) { client, priority in
            try await client.updateGithubConnection(
                path: .init(id: connection.id), body: .json(.init(priority: priority))
            )
            .ok.body.json
        }
    }

    /// Leaving the Core.
    func reset() {
        removals.cancelAll()
        gitHubSheet = nil
    }
}
