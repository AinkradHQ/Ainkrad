import AinkradKit
import AinkradUI
import Foundation
import Observation

/// What Settings ask Core for and change there (Ahmed, 2026-12-14, the approved mockup `Designs/rebuild/settings`),
/// split by what it is about: this Mac (`thisMac`), the agent accounts (`logins`) and GitHub (`gitHub`). This one loads
/// them, hands each its events, and opens Logins with a sheet from elsewhere.
@MainActor @Observable
final class SettingsModel {
    let thisMac: ThisMacModel
    let logins: LoginsModel
    let gitHub: GitHubModel
    /// General → Backups: Core's database backups.
    let backups: BackupsModel
    /// AI Sessions → Always allowed: the commands the person always allows.
    let rules: PermissionRulesModel
    /// The row that just changed, on any page.
    let flash: RowFlash
    /// A sheet asked for from outside Logins (Machines' Add Account…, the debug walk), opened by Logins once it shows.
    var pendingSheet: PendingSheet?
    @ObservationIgnored private let context: SettingsContext

    enum PendingSheet: Equatable {
        case agent(LoginAgent)
        case gitHub
    }

    var connected: Bool { context.core != nil }
    var connectionID: ObjectIdentifier? { context.account.connectionID }
    var stores: CoreStores { context.stores }

    init(account: CoreAccount, shell: ShellModel, setup: SetupModel) {
        let flash = RowFlash()
        let context = SettingsContext(account: account, shell: shell, flash: flash)
        self.flash = flash
        self.context = context
        thisMac = ThisMacModel(context: context, setup: setup)
        logins = LoginsModel(context: context)
        gitHub = GitHubModel(context: context)
        backups = BackupsModel(context: context)
        rules = PermissionRulesModel(context: context)
        logins.deviceID = { [thisMac] in thisMac.me?.id }
        thisMac.onLeave = { [logins, gitHub, flash] in
            logins.reset()
            gitHub.reset()
            flash.stop()
        }
    }

    /// This Mac, the accounts and GitHub, quietly, as each card shows without them: every page loads it when Settings
    /// show, so GitHub's state is the same on Projects as on Logins. The shared lists are loaded too when the live link
    /// hasn't filled them yet (Settings opened right at launch).
    func load() async {
        guard let core = context.core else { return }
        if !stores.runners.loaded { try? await stores.runners.reload(using: core) }
        if !stores.sessions.loaded { try? await stores.sessions.reload(using: core) }
        if !stores.logins.loaded { try? await stores.logins.reload(using: core) }
        async let me: Void = thisMac.load()
        async let github: Void = gitHub.refresh()
        _ = await (me, github)
    }

    /// The events no store keeps.
    func heard(_ event: Event) {
        logins.heard(event)
        rules.heard(event)
        gitHub.heard(event)
        thisMac.heard(event)
    }

    /// Opens Settings on Logins with the agent's sheet: from Machines' Add Account… and the debug walk.
    func showLogin(_ agent: LoginAgent) { showLogins(.agent(agent)) }

    /// Opens Settings on Logins with the GitHub sheet.
    func showGitHubLogin() { showLogins(.gitHub) }

    private func showLogins(_ sheet: PendingSheet) {
        let shell = context.shell
        let shown = shell.settingsOpen && shell.settings.page == .logins
        shell.settings.open(.logins)
        if !shell.settingsOpen { shell.go(.settings) }
        if shown { open(sheet) } else { pendingSheet = sheet }
    }

    /// Logins is on screen: the sheet asked for opens now.
    func openPendingSheet() {
        guard let sheet = pendingSheet else { return }
        pendingSheet = nil
        open(sheet)
    }

    private func open(_ sheet: PendingSheet) {
        switch sheet {
        case .agent(let agent): logins.logIn(agent)
        case .gitHub: Task { await gitHub.logIn() }
        }
    }
}
