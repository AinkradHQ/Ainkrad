import AinkradKit
import AinkradUI
import Foundation
import Observation

/// Settings → Logins' agent accounts (contracts C6): the accounts in priority order, the login sheet, logging out with
/// Undo, moving and renaming, and the toast when Core moves a session to the next account.
@MainActor @Observable
final class LoginsModel {
    /// The agent login sheet, while open.
    var loginSheet: LoginFlow?
    let removals: PendingRemovals
    @ObservationIgnored private let context: SettingsContext
    /// This Mac's device id, for the CLI it starts (`ThisMacModel.me`).
    @ObservationIgnored var deviceID: () -> String? = { nil }

    init(context: SettingsContext) {
        self.context = context
        removals = PendingRemovals(context: context)
    }

    private var stores: CoreStores { context.stores }

    /// The agent accounts Core holds (the shared stores keep them live), without those logged out here.
    var accounts: [LoginAccount] {
        stores.logins.records.map(LoginAccount.init).filter { !removals.leaving.contains($0.id) }
    }

    func accounts(of agent: String) -> [LoginAccount] { LoginAccount.of(agent, in: accounts) }

    func isLoggedIn(_ agent: String) -> Bool { accounts(of: agent).contains(where: \.isReady) }

    func heard(_ event: Event) {
        switch event.kind {
        // The shared store keeps the accounts; here only their rows flash.
        case "login.updated", "login.deleted": context.flash.mark(event.subject)
        case "login.switched": switched(event)
        default: break
        }
    }

    // MARK: The sheet

    /// Log In…: opens the agent's sheet. `adding` is Add Account… (another account for an agent that has one).
    /// `replacing` is Log In Again on that account: its login is replaced and it keeps its place.
    func logIn(_ agent: LoginAgent, adding: Bool = false, replacing: String? = nil) {
        loginSheet?.cancel()
        loginSheet = LoginFlow(
            agent: agent, adding: adding && !accounts(of: agent.id).isEmpty, replacing: replacing,
            launch: { [weak self] (via: [String]) async throws(LoginLaunchError) -> any LoginProcess in
                guard let self else { throw .notConnected }
                return try await self.launch(agent, replacing: replacing, via: via)
            },
            saveKey: { [weak self] key in
                await self?.save(key, for: agent, replacing: replacing)
                    ?? .failed(LoginLaunchError.notConnected.message)
            },
            finished: { [weak self] in self?.loggedIn(agent) },
            loadProviders: { () async throws(LoginLaunchError) -> [OpenCodeProvider] in
                guard let binary = CLILoginProcess.findBinary() else { throw .noBinary }
                return try await CLILoginProcess.providers(binary: binary)
            })
    }

    private func launch(
        _ agent: LoginAgent, replacing: String?, via: [String]
    ) async throws(LoginLaunchError) -> any LoginProcess {
        guard let device = deviceID() else { throw .notConnected }
        guard let binary = CLILoginProcess.findBinary() else { throw .noBinary }
        guard let connection = await context.account.cliConnection(deviceID: device) else { throw .notConnected }
        return CLILoginProcess(
            binary: binary, agent: agent.id, connection: connection, replacing: replacing,
            via: via)
    }

    /// Saves an API key: a new account (`POST /logins`), or on Log In Again that account's new value
    /// (`PUT /logins/{id}`, which makes it ready again in its place). A provider's key is the variable it reads.
    private func save(_ secret: LoginSecret, for agent: LoginAgent, replacing: String?) async -> LoginKeyResult {
        guard let core = context.core else { return .failed(LoginLaunchError.notConnected.message) }
        let (value, label): (Components.Schemas.LoginValue, String?) =
            switch secret {
            case .key(let key): (.case2(.init(kind: "api_key", value: key)), nil)
            case .variable(let name, let key, let label):
                (.case1(.init(kind: "subscription", env: .init(additionalProperties: [name: key]))), label)
            }
        do {
            let added = try await core.call {
                if let replacing {
                    try await $0.replaceLogin(
                        path: .init(id: replacing), body: .json(.init(value1: value, value2: .init(agent: agent.id)))
                    ).ok.body.json
                } else {
                    try await $0.addLogin(
                        body: .json(.init(value1: value, value2: .init(agent: agent.id, label: label)))
                    )
                    .created.body.json
                }
            }
            stores.logins.upsert(added)
            return .saved(id: added.id, label: added.label)
        } catch {
            return .failed(error.line)
        }
    }

    private func loggedIn(_ agent: LoginAgent) {
        let added = loginSheet?.added
        context.flash.mark(added?.id ?? agent.id)
        let adding = loginSheet?.adding ?? false
        context.toast(
            ToastItem(
                adding
                    ? "Added \(added?.label ?? "an account") to \(agent.name). It is used after the accounts above it."
                    : "Logged in to \(agent.name). Every machine can use it."))
        Task { [stores, context] in
            guard let core = context.core else { return }
            try? await stores.logins.reload(using: core)
        }
    }

    // MARK: The list

    /// Log Out (confirmed): the row goes at once; Core is told when the toast's Undo has passed.
    func logOut(_ login: LoginAccount) {
        let others = accounts(of: login.agent).count > 1
        let words = "Logged out of \(others ? login.label : LoginAgent.named(login.agent).name)"
        removals.remove(login.id, words: words) { [stores] core throws(CoreError) in
            _ = try await core.call { try await $0.deleteLogin(path: .init(id: login.id)).noContent }
            stores.logins.remove(login.id)
        }
    }

    /// Move Up, Move Down or a drag: the account's new place in its agent's order (`PATCH /logins/{id}`).
    func move(_ login: LoginAccount, to index: Int) {
        let shown = Set(accounts(of: login.agent).map(\.id))
        let list = stores.logins.records.filter { shown.contains($0.id) }.sorted { $0.priority < $1.priority }
        guard let record = list.first(where: { $0.id == login.id }) else { return }
        movePriority(record, to: index, in: list, store: stores.logins, context: context, priority: \.priority) {
            client, priority in
            try await client.updateLogin(path: .init(id: login.id), body: .json(.init(priority: priority))).ok.body.json
        }
    }

    /// Rename… on an account (`PATCH /logins/{id} {label}`).
    func rename(_ login: LoginAccount, to label: String) async {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let core = context.core, !label.isEmpty, label != login.label else { return }
        do throws(CoreError) {
            let updated = try await core.call {
                try await $0.updateLogin(path: .init(id: login.id), body: .json(.init(label: label))).ok.body.json
            }
            stores.logins.upsert(updated)
            context.flash.mark(login.id)
        } catch {
            context.say("Unable to rename the account. \(error.line)")
        }
    }

    // MARK: Switches

    /// Core moved a session to the next account, or kept it where it was (`login.switched`): a toast says why.
    private func switched(_ event: Event) {
        struct Switch: Decodable {
            let agent: String?
            let from: String
            /// nil: the session stayed (it is pinned, or no other account was ready).
            let to: String?
            /// Why: `limit` (the default) or `expired`.
            let reason: String?
            /// The session is pinned to `from`, so it stays on it.
            let pinned: Bool?
        }
        guard let change = try? event.data(as: Switch.self) else { return }
        let all = stores.logins.records.map(LoginAccount.init)
        let from = all.first { $0.id == change.from }
        let to = change.to.flatMap { id in all.first { $0.id == id } }
        let agent = LoginAgent.named(change.agent ?? to?.agent ?? from?.agent ?? "")
        let words = Self.switchWords(
            agent: agent.name, from: from?.label ?? "The last account",
            to: change.to == nil ? nil : to?.label ?? "the next account",
            expired: change.reason == "expired", pinned: change.pinned ?? false)
        context.toast(ToastItem(words, kind: change.to == nil ? .warn : .info))
    }

    /// The auto-switch toast: "Claude Code switched to b — a hit its limit." (or "… a's login expired."); a pinned
    /// session that stays: "a hit its limit. This AI Session stays on it (pinned)."; with no other ready account
    /// "a hit its limit. Claude Code has no other ready account."
    static func switchWords(agent: String, from: String, to: String?, expired: Bool, pinned: Bool = false) -> String {
        let why = expired ? "\(from)'s login expired" : "\(from) hit its limit"
        guard let to else {
            return pinned
                ? "\(why). This AI Session stays on it (pinned)." : "\(why). \(agent) has no other ready account."
        }
        return "\(agent) switched to \(to) — \(why)."
    }

    /// Leaving the Core.
    func reset() {
        removals.cancelAll()
        loginSheet?.cancel()
        loginSheet = nil
    }
}
