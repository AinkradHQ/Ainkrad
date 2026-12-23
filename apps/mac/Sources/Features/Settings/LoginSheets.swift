import AinkradUI
import AppKit
import SwiftUI

// MARK: The agent login sheet

/// Log In to an agent (the mockup's `sheet.js`): the agent, the link, your Core; under it one step and one primary action.
struct LoginSheet: View {
    let flow: LoginFlow
    @Environment(SettingsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @FocusState private var fieldFocused: Bool

    var body: some View {
        @Bindable var flow = flow
        let agent = flow.agent
        CoreStepSheet(
            flow.adding ? "Add a \(agent.name) account" : "Log In to \(agent.name)",
            from: CoreStepNode(symbol: agent.symbol, mark: agent.id, title: agent.name, line: line, failed: failed),
            to: CoreStepNode(symbol: "server.rack", title: "Your Core", line: shell.coreName ?? "Core"),
            link: link, step: stepKey
        ) {
            stepBody
        } footer: {
            footer
        }
        .onChange(of: stepKey) { fieldFocused = flow.step == .code || flow.machine.asksForKey }
        // On the done step there is nothing to cancel: Esc is Done.
        .background {
            Button("Done", action: close).keyboardShortcut(.cancelAction)
                .coreHiddenShortcuts(active: flow.step == .done)
        }
        // While it asks for the code, a code copied in the browser goes in by itself.
        .task(id: flow.step == .code) {
            guard flow.step == .code else { return }
            for await text in Clipboard.copies() { flow.copied(text) }
        }
        // However the sheet goes, the CLI stops with it.
        .onDisappear { flow.cancel() }
    }

    private var failed: Bool {
        if case .failed = flow.step { return true }
        return false
    }

    private var stepKey: String {
        switch flow.step {
        case .start: "start"
        case .key: "key"
        case .waiting: "waiting"
        case .code: "code"
        case .device: "device"
        case .providers: "providers"
        case .providerKey(let provider): "key:\(provider.id)"
        case .done: "done"
        case .failed(let why): "failed:\(why)"
        }
    }

    private var line: String {
        switch flow.step {
        case .start: flow.adding ? "New account" : "Not logged in"
        case .key: "API key"
        case .providers: "Pick a provider"
        case .providerKey(let provider): provider.name
        case .waiting: "Signing in…"
        case .code, .device: "Almost there"
        case .done: "Logged in"
        case .failed: "Didn't finish"
        }
    }

    private var link: CoreStepLinkState {
        switch flow.step {
        case .waiting, .device: .running
        case .done: .done
        case .failed: .cut
        default: .idle
        }
    }

    @ViewBuilder private var stepBody: some View {
        @Bindable var flow = flow
        switch flow.step {
        case .start where flow.agent.providers:
            CoreStepText(
                "Add an API key",
                line:
                    "OpenCode runs on its free models without one. Add a key for OpenCode, or for any provider it uses."
            )
        case .start:
            CoreStepText("Continue in your browser", line: "Sign in with \(flow.agent.account), then come back.")
        case .key:
            CoreStepText("Use an API key", line: "Core keeps it encrypted.") { keyField }
        case .providers:
            CoreStepText("Pick a provider") { ProviderList(flow: flow) }
        case .providerKey(let provider):
            CoreStepText(
                "\(provider.name) API key", line: "OpenCode reads it as \(provider.variable). Core keeps it encrypted."
            ) {
                keyField
            }
        case .waiting:
            CoreStepText("Waiting for the browser…", line: "Finish signing in there.")
        case .code:
            CoreStepText("Paste the code from the browser") {
                CoreCodeField("Code", text: $flow.code, focus: $fieldFocused, submit: flow.sendCode) {
                    Button("Paste") { flow.code = NSPasteboard.general.string(forType: .string) ?? flow.code }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                }
            }
        case .device(let code):
            CoreStepText("Enter this code in the browser", line: "It's on the clipboard too.") {
                CoreCodeField("", text: .constant(code), kind: .readOnly) {
                    Button("Copy") {
                        CoreClipboard.copy(code)
                        shell.toast = ToastItem("Copied the code \(code)")
                    }
                    .buttonStyle(CoreButtonStyle(.plain, size: .small))
                }
            }
        case .done:
            CoreStepText("Logged in to \(flow.agent.name)", line: "Every machine can use it.")
        case .failed(let why):
            CoreStepText("The login didn't finish", line: why)
        }
    }

    private var keyField: some View {
        @Bindable var flow = flow
        return CoreCodeField(
            "API key", text: $flow.key, kind: .secret, focus: $fieldFocused,
            submit: { Task { await flow.saveTheKey() } }
        ) {
            EmptyView()
        }
    }

    @ViewBuilder private var footer: some View {
        switch flow.step {
        case .start where flow.agent.providers:
            link("Another provider…") { Task { await flow.chooseProvider() } }
            Spacer()
            cancel
            primary("Use OpenCode Key") { flow.pick(.openCode) }
        case .providers:
            Spacer()
            cancel
        case .providerKey:
            link("Pick another provider") { Task { await flow.chooseProvider() } }
            Spacer()
            cancel
            primary("Save", busy: flow.saving) { Task { await flow.saveTheKey() } }
                .disabled(flow.key.trimmingCharacters(in: .whitespaces).isEmpty)
        case .start:
            if flow.agent.takesKey { link("Use an API key instead") { flow.useKey() } }
            Spacer()
            cancel
            primary("Open Browser…") { Task { await flow.openBrowser() } }
        case .key:
            if flow.agent.browser { link("Use the browser instead") { flow.useBrowser() } }
            Spacer()
            cancel
            primary("Save", busy: flow.saving) { Task { await flow.saveTheKey() } }
                .disabled(flow.key.trimmingCharacters(in: .whitespaces).isEmpty)
        case .waiting, .device:
            Spacer()
            cancel
        case .code:
            Spacer()
            cancel
            primary("Continue", action: flow.sendCode)
                .disabled(flow.code.trimmingCharacters(in: .whitespaces).isEmpty)
        case .done:
            Spacer()
            primary("Done", action: close)
        case .failed:
            Spacer()
            cancel
            primary("Try Again", symbol: "arrow.clockwise") { Task { await flow.tryAgain() } }
        }
    }

    private var cancel: some View {
        Button("Cancel", action: close).buttonStyle(CoreButtonStyle(.secondary)).fixedSize().coreShortcut(.cancel)
    }

    private func primary(
        _ title: String, symbol: String? = nil, busy: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        .buttonStyle(CoreButtonStyle(.prominent, busy: busy))
        // A button's label is one line: "Open Browser…" wrapped when the footer was tight.
        .fixedSize()
        .coreShortcut(.primary)
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).underline().coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
        }
        .buttonStyle(CoreQuietPressStyle())
        // One line, like the buttons beside it.
        .fixedSize()
    }

    private func close() {
        flow.cancel()
        model.logins.loginSheet = nil
    }
}

// MARK: The GitHub sheet

/// Log In to GitHub: Core asks GitHub for a device code; type it at GitHub, and the sheet says when Core has the login.
struct GitHubLoginSheet: View {
    @Environment(SettingsModel.self) private var model
    @Environment(ShellModel.self) private var shell
    @FocusState private var tokenFocused: Bool
    /// Where a new token is made, with the scopes Core uses filled in.
    private static let newToken = URL(
        string: "https://github.com/settings/tokens/new?scopes=repo,read:org,workflow&description=Ainkrad")
    var body: some View {
        let step = model.gitHub.gitHubSheet ?? .starting
        CoreStepSheet(
            model.gitHub.addingConnection ? "Add a GitHub connection" : "Log In to GitHub",
            from: CoreStepNode(
                symbol: githubSymbol, mark: "github", title: "GitHub", line: line(step), failed: isFailed(step)),
            to: CoreStepNode(symbol: "server.rack", title: "Your Core", line: shell.coreName ?? "Core"),
            link: link(step), step: key(step)
        ) {
            switch step {
            case .starting:
                CoreStepText("Asking GitHub for a code…")
            case .code(let code, _):
                CoreStepText("Enter this code on GitHub", line: "Waiting for GitHub…") {
                    CoreCodeField("", text: .constant(code), kind: .readOnly) {
                        Button("Copy") {
                            CoreClipboard.copy(code)
                            shell.toast = ToastItem("Copied the code \(code)")
                        }
                        .buttonStyle(CoreButtonStyle(.plain, size: .small))
                    }
                }
            case .token:
                @Bindable var gitHub = model.gitHub
                CoreStepText(
                    "Paste a personal access token",
                    line: "Classic or fine-grained, with access to your repos. Core keeps it encrypted."
                ) {
                    CoreCodeField(
                        "Token", text: $gitHub.token, kind: .secret, focus: $tokenFocused,
                        submit: { Task { await model.gitHub.saveToken() } }
                    ) {
                        Button("Create…") { if let url = Self.newToken { NSWorkspace.shared.open(url) } }
                            .buttonStyle(CoreButtonStyle(.plain, size: .small))
                            .help("Make a token on GitHub with the access Core needs")
                    }
                }
            case .done(let login):
                CoreStepText(
                    model.gitHub.addingConnection ? "Connected @\(login)" : "Logged in as @\(login)",
                    line: "Projects can use your repos and pull requests.")
            case .failed(let why):
                CoreStepText("The login didn't finish", line: why)
            }
        } footer: {
            switch step {
            case .starting, .code: link("Use a token instead", action: model.gitHub.useToken)
            case .token:
                link("Use the device login instead") {
                    Task { await model.gitHub.logIn(adding: model.gitHub.addingConnection) }
                }
            default: EmptyView()
            }
            Spacer()
            switch step {
            case .starting:
                cancel
            case .token:
                cancel
                Button("Save") { Task { await model.gitHub.saveToken() } }
                    .buttonStyle(CoreButtonStyle(.prominent, busy: model.gitHub.savingToken)).coreShortcut(.primary)
                    .disabled(model.gitHub.token.trimmingCharacters(in: .whitespaces).isEmpty)
            case .code(_, let url):
                cancel
                Button("Open \(url?.host().map { $0 + (url?.path ?? "") } ?? "GitHub")") {
                    if let url { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(CoreButtonStyle(.prominent)).coreShortcut(.primary)
            case .done(let login):
                Button("Done") {
                    model.gitHub.gitHubSheet = nil
                    shell.toast = ToastItem(
                        model.gitHub.addingConnection
                            ? "Added the GitHub connection @\(login)" : "Logged in to GitHub as @\(login)")
                }.buttonStyle(CoreButtonStyle(.prominent)).coreShortcut(.primary)
            case .failed:
                cancel
                Button {
                    Task { await model.gitHub.tryAgain() }
                } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(CoreButtonStyle(.prominent)).coreShortcut(.primary)
            }
        }
        .onChange(of: key(step)) { tokenFocused = step == .token }
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).underline().coreFont(size: MacTextSize.detail).foregroundStyle(GlassInk.secondary)
        }
        .buttonStyle(CoreQuietPressStyle())
        // One line, like the buttons beside it.
        .fixedSize()
    }

    private var cancel: some View {
        Button("Cancel") { model.gitHub.cancel() }.buttonStyle(CoreButtonStyle(.secondary)).coreShortcut(.cancel)
    }

    private func line(_ step: GitHubModel.SheetStep) -> String {
        switch step {
        case .starting, .code: "Waiting for you"
        case .token: "Token"
        case .done(let login): "@\(login)"
        case .failed: "Didn't finish"
        }
    }

    private func link(_ step: GitHubModel.SheetStep) -> CoreStepLinkState {
        switch step {
        case .starting, .code: .running
        case .token: .idle
        case .done: .done
        case .failed: .cut
        }
    }

    private func isFailed(_ step: GitHubModel.SheetStep) -> Bool {
        if case .failed = step { return true }
        return false
    }

    private func key(_ step: GitHubModel.SheetStep) -> String {
        switch step {
        case .starting: "starting"
        case .code: "code"
        case .token: "token"
        case .done: "done"
        case .failed(let why): "failed:\(why)"
        }
    }
}
