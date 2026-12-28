import AinkradKit
import AinkradUI
import SwiftUI

/// Under the greeting until the first project exists: the three things a new desktop needs, each a button that opens
/// its sheet, ticked once done. After setup the desktop was empty but for the launcher hint, and a new user was stuck
/// (2026-12-25 walk).
struct GetStarted: View {
    @Environment(ShellModel.self) private var shell
    @Environment(SettingsModel.self) private var settings
    @Environment(ProjectsModel.self) private var projects

    private var gitHub: Bool { settings.gitHub.signedInLogin != nil }
    private var agent: Bool { !settings.logins.accounts.isEmpty }
    private var project: Bool { !projects.stores.projects.records.isEmpty }

    var body: some View {
        // Only while Core's lists are in: a flash of "Connect GitHub" for a connected Core reads as a bug.
        if projects.stores.projects.loaded, projects.stores.github.loaded, !project {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("Get started").coreFont(size: MacTextSize.body, weight: .semibold)
                step(1, "Connect GitHub", done: gitHub, help: "Let Core reach your repos and pull requests") {
                    settings.showGitHubLogin()
                }
                step(2, "Log in to an agent", done: agent, help: "Sign in to Claude Code, Codex or another agent") {
                    settings.showLogin(LoginAgent.named("claude"))
                }
                step(3, "Make your first project", done: project, help: "Pick the repos an AI Session works in") {
                    shell.perform(.newProject)
                }
            }
            .padding(Space.s4)
            .frame(width: Self.width, alignment: .leading)
            .coreGlass()
        }
    }

    /// Wide enough for the longest step and its help on one line each, narrow enough to sit under the greeting.
    static let width: CGFloat = 320

    private func step(_ n: Int, _ title: String, done: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.s3) {
                Image(systemName: done ? "checkmark.square.fill" : "\(n).square")
                    .foregroundStyle(done ? GlassInk.secondary : GlassInk.primary)
                Text(title).strikethrough(done, color: GlassInk.tertiary)
                    .foregroundStyle(done ? GlassInk.tertiary : GlassInk.primary)
                Spacer(minLength: 0)
                if !done { Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(GlassInk.tertiary) }
            }
            .coreFont(size: MacTextSize.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(CoreQuietPressStyle())
        .disabled(done)
        .help(done ? "Done" : help)
    }
}
