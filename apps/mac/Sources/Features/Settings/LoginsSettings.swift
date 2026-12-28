import AinkradKit
import AinkradUI
import AppKit
import SwiftUI

/// Logins (the approved mockup's `accounts.js`): each agent with its accounts in priority order under it, GitHub with
/// its connections, and a live picture beside each. Accounts come from the shared stores (`GET /logins`, kept live by
/// `login.*`); GitHub from `GET /github` and `github.*`. Log In… and Add Account… open the login sheet.
struct LoginsSettings: View {
    @Environment(SettingsModel.self) private var model
    @State private var leavingAccount: LoginAccount?
    @State private var leavingConnection: GitHubConnection?
    @State private var renaming: LoginAccount?

    var body: some View {
        @Bindable var logins = model.logins
        VStack(spacing: Space.s4) {
            GlassSection(
                "Agents", sub: "Log in once here. Every machine uses Core's accounts.", symbol: "key",
                hue: .accent, index: 0
            ) {
                CorePreviewSplit {
                    ForEach(LoginAgent.all) { agent in
                        AgentGroup(agent: agent, askLogOut: { leavingAccount = $0 }, askRename: { renaming = $0 })
                    }
                } preview: {
                    AgentFan(holding: holding)
                }
            }
            .settingsCard("agents")
            GitHubCard { leavingConnection = $0 }
                .settingsCard("github")
        }
        .coreModal(item: $logins.loginSheet) { flow in LoginSheet(flow: flow) }
        // A login modal asked for from elsewhere (Machines' Add Account…, the debug walk) opens once this page shows.
        .onAppear { model.openPendingSheet() }
        .onChange(of: model.pendingSheet) { model.openPendingSheet() }
        .coreModal(item: $renaming) { login in RenameAccountSheet(login: login) { renaming = nil } }
        .coreModal(
            isPresented: Binding(get: { model.gitHub.gitHubSheet != nil }, set: { if !$0 { model.gitHub.cancel() } })
        ) {
            GitHubLoginSheet()
        }
        .coreConfirm(
            "Log out of \(leavingAccount.map(title) ?? "")?",
            isPresented: Binding(get: { leavingAccount != nil }, set: { if !$0 { leavingAccount = nil } }),
            message: leavingAccount.map(logoutMessage) ?? "", confirmTitle: "Log Out", destructive: true
        ) {
            if let login = leavingAccount { model.logins.logOut(login) }
        }
        .coreConfirm(
            "Log out of @\(leavingConnection?.login ?? "")?",
            isPresented: Binding(get: { leavingConnection != nil }, set: { if !$0 { leavingConnection = nil } }),
            message: model.gitHub.shownConnections.count > 1
                ? "Repos it reached use another connection if one can reach them."
                : "Projects can’t open pull requests until you log in again.",
            confirmTitle: "Log Out", destructive: true
        ) {
            if let connection = leavingConnection { model.gitHub.logOut(connection) }
        }
    }

    /// While an agent's sheet is open its line keeps its old look, so the change plays once the sheet closes.
    private var holding: Set<String> {
        guard let flow = model.logins.loginSheet, !flow.step.isOver else { return [] }
        return [flow.agent.id]
    }

    private func title(_ login: LoginAccount) -> String {
        model.logins.accounts(of: login.agent).count > 1 ? login.label : LoginAgent.named(login.agent).name
    }

    private func logoutMessage(_ login: LoginAccount) -> String {
        model.logins.accounts(of: login.agent).count > 1
            ? "\(LoginAgent.named(login.agent).name) uses the next account in the list."
            : "Its sessions can't start until it has another account."
    }
}

// MARK: An agent and its accounts

/// An agent's row, then its accounts indented under its name; without one, a single row with Log In….
private struct AgentGroup: View {
    let agent: LoginAgent
    let askLogOut: (LoginAccount) -> Void
    let askRename: (LoginAccount) -> Void
    @Environment(SettingsModel.self) private var model
    @Environment(ShellModel.self) private var shell

    var body: some View {
        let accounts = model.logins.accounts(of: agent.id)
        let busy = model.logins.loginSheet?.agent == agent && model.logins.loginSheet?.step.isOver == false
        if accounts.isEmpty {
            CoreSettingLine(agent.name, symbol: agent.symbol, mark: agent.id) {
                if busy {
                    CoreStatusLine("Logging in…", color: GlassInk.live, breathe: true)
                } else {
                    CoreStatusLine("No account · its sessions can't start", color: GlassInk.tertiary)
                }
            } trailing: {
                if !busy {
                    Button("Log In…") { model.logins.logIn(agent) }.buttonStyle(CoreButtonStyle(.secondary))
                        .disabled(!model.connected)
                }
            }
            .coreFlash(while: model.flash.flashingRow == agent.id)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                CoreSettingLine(agent.name, symbol: agent.symbol, mark: agent.id) {
                    if busy {
                        CoreStatusLine("Adding an account…", color: GlassInk.live, breathe: true)
                    } else {
                        // "· Auto" meant nothing on its own (2026-12-25 walk): what Auto does, in words.
                        Text(
                            verbatim: accounts.count > 1
                                ? "\(accounts.count) accounts · switches when one hits its limit" : "1 account")
                    }
                } trailing: {
                    Button {
                        model.logins.logIn(agent, adding: true)
                    } label: {
                        Label("Add Account…", systemImage: "plus")
                    }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    .disabled(!model.connected || busy)
                }
                .coreFlash(while: model.flash.flashingRow == agent.id)
                CorePriorityList(
                    accounts, inUse: LoginAccount.inUse(accounts)?.id, title: \.label, spoken: \.spoken,
                    menu: { login, index in
                        // Log In Again and Install on a Machine… are in the menu too, so VoiceOver (which reads a row
                        // as one) can reach them.
                        (index == firstReady(accounts)
                            && MachineCount.ready(agent.id, in: model.stores.runners.records) == 0
                            ? [
                                CoreDropdownItem("Install on a Machine…", symbol: Route.machines.symbol) {
                                    shell.openMachine?(nil)
                                }
                            ] : [])
                            + (login.state == .expired
                                ? [
                                    CoreDropdownItem("Log In Again", symbol: "arrow.clockwise") {
                                        model.logins.logIn(agent, replacing: login.id)
                                    }
                                ] : [])
                            + [
                                CoreDropdownItem("Rename…", symbol: "pencil") { askRename(login) },
                                CoreDropdownItem(
                                    "Log Out…", symbol: "rectangle.portrait.and.arrow.right", destructive: true
                                ) {
                                    askLogOut(login)
                                },
                            ]
                    },
                    move: { model.logins.move($0, to: $1) }
                ) { login, index in
                    AccountLines(login: login, first: index == firstReady(accounts)) {
                        model.logins.logIn(agent, replacing: login.id)
                    }
                }
                if accounts.count > 1 {
                    RuleLine("Uses the first ready account and switches when one hits its limit.")
                }
            }
            .animation(Motion.out(Motion.ui), value: accounts.map(\.id))
        }
    }

    private func firstReady(_ accounts: [LoginAccount]) -> Int? { accounts.firstIndex(where: \.isReady) }
}

/// How an account is: Ready (with where), Limit reached, or Expired with Log In Again.
private struct AccountLines: View {
    let login: LoginAccount
    /// The first ready account: it says when it was updated and on how many machines it's ready.
    let first: Bool
    let relogin: () -> Void
    @Environment(SettingsModel.self) private var model
    @Environment(ShellModel.self) private var shell

    var body: some View {
        Group {
            switch login.state {
            case .ready:
                CoreFlow(spacing: Space.s2, lineSpacing: Space.s1) {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        CoreStatusLine(
                            first
                                ? "Ready · updated \(RelativeAge.ago(login.updatedAt, now: context.date))" : "Ready",
                            color: GlassInk.green)
                    }
                    if first {
                        let count = MachineCount.ready(login.agent, in: model.stores.runners.records)
                        if count == 0 {
                            // "Ready on 0 machines" left a new user stuck (2026-12-25 walk): the way on, as a button.
                            Button("Install on a Machine…") { shell.openMachine?(nil) }
                                .buttonStyle(CoreButtonStyle(.secondary, size: .small))
                                .help("No machine has this agent yet. A machine's page installs it.")
                        } else {
                            CoreChip(
                                "Ready on \(Plural.of(count, "machine"))", symbol: Route.machines.symbol, compact: true)
                        }
                    }
                }
            case .limited(let until):
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    CoreStatusLine(
                        ["Limit reached", LoginAccount.back(until, now: context.date)].compactMap { $0 }.joined(
                            separator: " · "), color: GlassInk.amber
                    )
                    .foregroundStyle(GlassInk.amberInk)
                }
            case .expired:
                ExpiredLine(relogin: relogin)
            }
        }
        .coreFlash(while: model.flash.flashingRow == login.id)
    }
}

/// "Expired · Log In Again", for an account or a GitHub connection whose login no longer works.
private struct ExpiredLine: View {
    let relogin: () -> Void

    var body: some View {
        HStack(spacing: Space.s1) {
            CoreStatusLine("Expired ·", color: GlassInk.red).foregroundStyle(GlassInk.redInk)
            Button(action: relogin) {
                Text("Log In Again").underline().fontWeight(.semibold).foregroundStyle(GlassInk.redInk)
            }
            .buttonStyle(CoreQuietPressStyle())
        }
    }
}

/// A quiet line under a group that says how its order is used.
struct RuleLine: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text).coreFont(size: MacTextSize.meta).foregroundStyle(GlassInk.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, CorePriorityMetrics.indent)
            .padding(.top, Space.half)
            .padding(.bottom, Space.s2)
    }
}

/// "1 machine", "2 accounts".
enum Plural {
    static func of(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
}

enum MachineCount {
    /// The online machines that have the agent ready.
    static func ready(_ agent: String, in runners: [Runner]) -> Int {
        runners.filter { $0.online && $0.agents.contains { $0.id == agent && $0.ready } }.count
    }
}

// MARK: GitHub

/// GitHub's card: its connections in priority order (or Log In…), Add Connection… in the header, and the picture.
private struct GitHubCard: View {
    let askLogOut: (GitHubConnection) -> Void
    @Environment(SettingsModel.self) private var model

    var body: some View {
        let connections = model.gitHub.shownConnections
        let busy = model.gitHub.gitHubSheet != nil && model.gitHub.addingConnection
        GlassSection(
            "GitHub", sub: subtitle(connections, busy: busy), symbol: githubSymbol, mark: "github", hue: .accent,
            index: 1
        ) {
            if !connections.isEmpty {
                Button {
                    Task { await model.gitHub.logIn(adding: true) }
                } label: {
                    Label("Add Connection…", systemImage: "plus")
                }
                .buttonStyle(CoreButtonStyle(.plain, size: .small))
                .disabled(!model.connected || model.gitHub.gitHubSheet != nil)
            }
        } content: {
            VStack(alignment: .leading, spacing: Space.s1) {
                CorePreviewSplit {
                    if connections.isEmpty {
                        // Not "GitHub" again under the card's own "GitHub" title (2026-12-25 walk).
                        CoreSettingLine("Account", symbol: githubSymbol, mark: "github") {
                            CoreStatusLine(
                                model.gitHub.gitHubState == .unknown
                                    ? "Checking…" : "Not logged in · Projects can’t open pull requests",
                                color: GlassInk.tertiary)
                        } trailing: {
                            Button("Log In…") { Task { await model.gitHub.logIn() } }
                                .buttonStyle(CoreButtonStyle(.secondary))
                                .disabled(!model.connected || model.gitHub.gitHubState == .unknown)
                        }
                        .coreFlash(while: model.flash.flashingRow == GitHubModel.emptyRow)
                    } else {
                        CorePriorityList(
                            connections, title: { "@\($0.login)" }, kind: \.kindName,
                            spoken: { $0.ready ? "Ready, \($0.repos) repos of its own" : "Expired" },
                            menu: { connection, _ in
                                (connection.ready
                                    ? []
                                    : [
                                        CoreDropdownItem("Log In Again", symbol: "arrow.clockwise") {
                                            Task { await model.gitHub.logIn() }
                                        }
                                    ])
                                    + [
                                        CoreDropdownItem(
                                            "Log Out…", symbol: "rectangle.portrait.and.arrow.right", destructive: true
                                        ) { askLogOut(connection) }
                                    ]
                            },
                            move: { model.gitHub.move($0, to: $1) }
                        ) { connection, _ in
                            if connection.ready {
                                // Its own repos: the New Project list also has its organizations' (100 vs 42, 2026-12-25 walk).
                                CoreStatusLine("Ready · \(connection.repos) repos of its own", color: GlassInk.green)
                                    .help("Repos it reaches through its organizations show in New Project too")
                            } else {
                                ExpiredLine { Task { await model.gitHub.logIn() } }
                            }
                        }
                        .coreFlash(while: connections.contains { $0.id == model.flash.flashingRow })
                        if connections.count > 1 {
                            RuleLine(
                                "Each repo uses the connection that can reach it; the first one is the default for new projects."
                            )
                        }
                    }
                } preview: {
                    GitHubPreview(connections: connections)
                }
                SettingsFoot(symbol: "lock", text: "Logins stay encrypted on Core.")
            }
        }
    }

    private func subtitle(_ connections: [GitHubConnection], busy: Bool) -> String {
        if busy { return "Adding a connection…" }
        return connections.isEmpty
            ? "For repos, branches and pull requests"
            : "\(Plural.of(connections.count, "connection")) · repos, branches and pull requests"
    }
}

/// Rename… on an account: the name lists show for it (`PATCH /logins/{id}`).
private struct RenameAccountSheet: View {
    let login: LoginAccount
    @Environment(SettingsModel.self) private var model
    /// Closes it: Cancel, or once the name is saved.
    let close: () -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        CoreSheet("Rename Account", symbol: "pencil", subtitle: "How Logins and AI Sessions name this account.") {
            CoreTextField("", placeholder: login.label, text: $name).focused(by: $focused).onSubmit(save)
        } footer: {
            CoreDialogFooter(
                cancel: CoreAction("Cancel", key: .cancel) { close() },
                primary: CoreAction("Rename", key: .primary, run: save))
        }
        .onAppear {
            name = login.label
            focused = true
        }
    }

    private func save() {
        let label = name
        close()
        Task { await model.logins.rename(login, to: label) }
    }
}
