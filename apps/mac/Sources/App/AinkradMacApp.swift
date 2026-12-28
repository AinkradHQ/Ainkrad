import AinkradUI
import AppKit
import SwiftUI

@main
struct AinkradMacApp: App {
    @NSApplicationDelegateAdaptor(QuitGate.self) private var quitGate
    @State private var shell: ShellModel
    @State private var account: CoreAccount
    @State private var setup: SetupModel
    @State private var lock: LockModel
    @State private var sessions: SessionsModel
    @State private var projects: ProjectsModel
    @State private var machines: MachinesModel
    @State private var terminals: TerminalsModel
    @State private var hosts: HostsModel
    @State private var lore: LoreModel
    @State private var settingsModel: SettingsModel
    @State private var updates: UpdatesModel
    private let feed: ShellFeed
    private let alerts: SessionAlerts
    @AppStorage(AppTheme.key) private var theme = AppTheme.system
    /// Watched so the menu bar is rebuilt when a shortcut changes: `Commands` don't follow the store on their own.
    @ObservedObject private var keys = ShortcutStore.shared
    /// What the menus show, published only when it changes (`MenuMirror`).
    @ObservedObject private var menus: MenuMirror

    /// Under unit tests the app is only the test host: no window, no full screen.
    static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        // Before any request: Core's answers an older build cached on disk (the device token, note bodies) go.
        CachePurge.atLaunch()
        let shell = ShellModel()
        // A login's settings file a crash or quit left behind holds this Mac's token: it goes first.
        CLILoginProcess.sweepLeftovers()
        if !Self.isTesting { Task.detached(priority: .utility) { CLILoginProcess.sweepOldPlaceOnce() } }
        // And when Ainkrad quits, whatever is still running.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in CLILoginProcess.sweepLeftovers() }
        Prefs.migrate(.standard)
        #if DEBUG
        if CommandLine.arguments.contains("-shellPreview") {
            shell.fillPreview()
            // `-shellOpen launcher|machines|running|asks|core|sessions,projects,zoom|overview|width|left`: open and
            // arrange what a screenshot needs, in order.
            let open = UserDefaults.standard.string(forKey: "shellOpen") ?? ""
            shell.launcherOpen = open == "launcher"
            shell.openMenu = StatusMenu(rawValue: open)
            for name in open.split(separator: ",") {
                switch name {
                case "zoom": shell.toggleZoom()
                case "overview": shell.toggleOverview()
                case "width": shell.cycleWidth()
                case "left": shell.focusNext(-1)
                default: if let route = Route(rawValue: String(name)) { shell.go(route) }
                }
            }
        }
        #endif
        let account = CoreAccount(shell: shell)
        let setup = SetupModel(account: account)
        #if DEBUG
        if CommandLine.arguments.contains("-shellPreview") {
            // `-setupPage link|manual|whereItRuns|install|pair|firstMachine[,error|warning|joined]`: Setup as a
            // screenshot needs it, with made-up data and no Core; without it, a paired Mac.
            account.preview(paired: UserDefaults.standard.string(forKey: "setupPage") == nil)
            if let page = UserDefaults.standard.string(forKey: "setupPage") {
                shell.link = .notConnected
                setup.preview(page)
            }
        }
        #endif
        let lock = LockModel()
        #if DEBUG
        if CommandLine.arguments.contains("-shellPreview") {
            lock.preview(UserDefaults.standard.string(forKey: "lockPreview"))
        }
        #endif
        let sessions = SessionsModel(stores: account.stores) { [account] in account.connection }
        shell.answerAsk = { [sessions] id, allow in await sessions.answerFromBell(id, allow: allow) }
        shell.openSession = { [sessions] id in sessions.selection = id }
        sessions.showToast = { [shell] toast in shell.toast = toast }
        let projects = ProjectsModel(stores: account.stores) { [account] in account.connection }
        projects.showToast = { [shell] toast in shell.toast = toast }
        projects.openSession = { [shell] id in shell.perform(.openSession(id: id)) }
        let machines = MachinesModel(stores: account.stores) { [account] in account.connection }
        machines.showToast = { [shell] toast in shell.toast = toast }
        shell.openMachine = { [shell, machines] id in
            machines.open = id
            shell.go(.machines)
        }
        sessions.openMachine = { [shell] id in shell.openMachine?(id) }
        machines.openSession = { [shell] id in shell.perform(.openSession(id: id)) }
        machines.openProject = { [shell, projects] id in
            projects.open = id
            shell.go(.projects)
        }
        #if DEBUG
        if CommandLine.arguments.contains("-shellPreview") { machines.preview() }
        #endif
        let terminals = TerminalsModel(stores: account.stores) { [account] in account.connection }
        terminals.showToast = { [shell] toast in shell.toast = toast }
        terminals.inFront = { [shell] in NSApp.isActive && shell.takesKeys(.terminals) }
        terminals.showApp = { [shell] in shell.go(.terminals) }
        terminals.showMachine = { [shell, machines] id in
            machines.open = id
            shell.go(.machines)
        }
        let hosts = HostsModel.wired(shell: shell, stores: account.stores, terminals: terminals) {
            [account] in account.connection
        }
        let lore = LoreModel.wired(shell: shell, stores: account.stores) { [account] in account.connection }
        // Before Ainkrad quits, the page's last typing and every save on its way reach Core; with none, it quits at once.
        let quit = QuitGate.coordinator
        quit.pendingWork = { [lore] in
            let page = NoteEditorHost.made
            return lore.workBeforeQuit(pageHoldsTyping: page?.isReady == true && page?.holdsTyping == true) {
                try? await page?.markdown()
            }
        }
        if !Self.isTesting { QuitGate.handleTerminateSignal() }
        let quitPanel = QuitPanel()
        quit.show = { [quit] on in quitPanel.show(on, quit: quit, over: MainWindow.window) }
        quit.canAsk = {
            guard let window = MainWindow.window, window.isVisible, !window.isMiniaturized, !NSApp.isHidden else {
                return false
            }
            // Logging out, restarting or shutting down: the Mac's quit says why, and never waits for an answer.
            let event = NSAppleEventManager.shared().currentAppleEvent
            return event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) == nil
        }
        shell.detachTerminal = { [terminals] in
            guard terminals.openID != nil else { return false }
            terminals.detach()
            return true
        }
        shell.newTerminal = { [terminals] advanced in
            if advanced { terminals.showSheet() } else { terminals.quickOpen() }
        }
        #if DEBUG
        if CommandLine.arguments.contains("-shellPreview") {
            terminals.preview()
            hosts.preview()
        }
        #endif
        let settingsModel = SettingsModel(account: account, shell: shell, setup: setup)
        account.onSignedOut = { [settingsModel] in settingsModel.thisMac.left() }
        let updates = UpdatesModel(stores: account.stores) { [account] in account.connection }
        updates.showToast = { [shell] toast in shell.toast = toast }
        // Back after Core restarted (an update it ran on its own, or a rollback): what it says now.
        account.stores.onLink = { [weak account, updates] up in
            Task {
                await account?.linked(up)
                if up { await updates.linkUp() }
            }
        }
        #if DEBUG
        if CommandLine.arguments.contains("-shellPreview") { updates.preview() }
        #endif
        account.stores.onEvent = { [weak account, projects, machines, terminals, hosts, settingsModel] event in
            account?.heard(event)
            projects.heard(event)
            machines.heard(event)
            terminals.heard(event)
            hosts.source.heard(event)
            settingsModel.heard(event)
            AppLog.note(event)
        }
        feed = ShellFeed(shell: shell, stores: account.stores)
        feed.start()
        alerts = SessionAlerts(shell: shell, stores: account.stores)
        alerts.isShowing = { [shell, sessions] id in
            NSApp.isActive && shell.route == .sessions && shell.stripInFront && sessions.selection == id
        }
        alerts.openTerminal = { [shell, terminals] id in
            terminals.open(id, fromList: false)
            shell.go(.terminals)
        }
        terminals.notifyBell = { [alerts] item in alerts.terminalBell(item) }
        // Back in front: the terminal on screen is seen, so its "Bell rang" goes.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [terminals] _ in MainActor.assumeIsolated { terminals.cameToFront() } }
        terminals.panelInFront = { [shell, sessions, terminals] id in
            NSApp.isActive && shell.takesKeys(.sessions) && sessions.panel == .terminal
                && terminals.item(id)?.folder.sessionID == sessions.selection
        }
        // Before Ainkrad quits, every terminal screen keeps where it stood ("Resumed" after a restart).
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [terminals] _ in MainActor.assumeIsolated { terminals.keepOffsets() } }
        alerts.start()
        #if DEBUG
        DebugSnapshot.listen(
            shell, projects: projects, sessions: sessions, machines: machines, terminals: terminals, hosts: hosts,
            lore: lore, settings: settingsModel, updates: updates)
        #endif
        _sessions = State(initialValue: sessions)
        _projects = State(initialValue: projects)
        _machines = State(initialValue: machines)
        _terminals = State(initialValue: terminals)
        _hosts = State(initialValue: hosts)
        _lore = State(initialValue: lore)
        _settingsModel = State(initialValue: settingsModel)
        _updates = State(initialValue: updates)
        menus = MenuMirror(shell: shell, terminals: terminals, hosts: hosts, lore: lore)
        _lock = State(initialValue: lock)
        _shell = State(initialValue: shell)
        _account = State(initialValue: account)
        _setup = State(initialValue: setup)
        // Lore's editor page loads a moment after launch, so the first note opens at once without slowing the launch:
        // making its web view takes about 250 ms on the main thread (a test host has no page to show).
        if !Self.isTesting {
            Task { @MainActor in
                try? await Task.sleep(for: NoteEditorHost.preloadDelay)
                NoteEditorHost.preload()
            }
        }
    }

    var body: some Scene {
        Window("Ainkrad", id: "main") {
            if !Self.isTesting {
                ShellView()
                    .background(MainWindow())
                    .environment(shell)
                    .environment(setup)
                    .environment(lock)
                    .environment(sessions)
                    .environment(projects)
                    .environment(machines)
                    .environment(terminals)
                    .environment(hosts)
                    .environment(lore)
                    .environment(settingsModel)
                    .environment(updates)
                    .environment(Wallpapers.shared)
                    .coreTheme()
                    // Loops rest while the window is hidden, minimised or covered.
                    .modifier(LoopsFollow())
                    .onAppear { theme.apply() }
                    .onChange(of: theme) { theme.apply() }
                    .task { await account.restore() }
                    .task(id: account.connectionID) { await account.follow() }
                    .task(id: account.connectionID) { await updates.watchCore() }
                    .task { await lock.watchTheMac() }
                    // `ainkrad://pair?core=…&code=…`, clicked where the Core printed it.
                    .onOpenURL { setup.open($0) }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(ShellView.designSize)
        .windowResizability(.contentMinSize)
        .commands {
            ShellCommands(shell: shell, keys: keys, menus: menus.state, terminals: terminals, hosts: hosts, lore: lore)
        }
    }
}

/// The menu bar: every command, at the keys the person gave it (Settings → Keyboard). File makes things, Go opens apps
/// and the top bar's menus, Window arranges windows and screens. The commands `ShellKeys` catches (they must leave text
/// fields alone) are listed without keys. Settings (⌘,) opens over the screen, or as a window on the strip (Settings →
/// Appearance → Open Settings).
struct ShellCommands: Commands {
    let shell: ShellModel
    @ObservedObject var keys: ShortcutStore
    /// What the menus show (`MenuMirror`): the models are only for the items' actions.
    let menus: MenuMirror.State
    let terminals: TerminalsModel
    let hosts: HostsModel
    let lore: LoreModel

    /// No Core yet: every item shows, greyed out, until Setup is done.
    private var locked: Bool { menus.locked }
    /// The Terminal menu, and whether ⌘W detaches.
    private var terminalMenu: TerminalMenuState { menus.terminal }
    private var hostMenu: HostMenuState { menus.host }
    private var loreMenu: LoreMenuState { menus.lore }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) { item(.settings) }
        CommandGroup(replacing: .newItem) {
            item(
                .newSession,
                title: hostMenu.inFront ? ShellShortcut.addHost.title : loreMenu.inFront ? "New Note" : nil)
            item(.newSessionAdvanced)
            Divider()
            item(.newProject)
            item(.addMachine)
            Divider()
            item(.newTerminal)
            item(.newTerminalAdvanced)
            Divider()
            item(.addHost)
        }
        // ⌘W closes the Settings overlay or the focused window on the strip; the desktop has none to close.
        CommandGroup(replacing: .saveItem) { item(.closeWindow, title: terminalMenu.open ? "Detach Terminal" : nil) }
        CommandMenu("Go") {
            item(.goTo)
            Divider()
            items(.apps)
            Divider()
            items(.topBar)
        }
        CommandGroup(before: .windowArrangement) {
            items(.windows, except: [.closeWindow])
            Divider()
            items(.screens)
            Divider()
        }
        CommandGroup(replacing: .help) { item(.keyboardShortcuts) }
        // The open terminal's actions, so their keys can be found (the header's icons say them too). ⌘W (Detach)
        // is File's Close item; ⌘⌫ (End…) stays off the menu, so it never takes the key from a text field.
        CommandMenu("Terminal") {
            Button(terminalMenu.splitTitle) { terminals.toggleSplit() }.keyboardShortcut(TerminalKey.split.shortcut)
                .disabled(!terminalMenu.splitEnabled)
            Button(terminalMenu.focusTitle) { terminals.toggleFocus() }.keyboardShortcut(TerminalKey.focus.shortcut)
                .disabled(!terminalMenu.open)
            Divider()
            Button("Next Terminal") { terminals.cycle(1) }.keyboardShortcut(TerminalKey.next.shortcut)
                .disabled(!terminalMenu.open)
            Button("Previous Terminal") { terminals.cycle(-1) }.keyboardShortcut(TerminalKey.previous.shortcut)
                .disabled(!terminalMenu.open)
            Divider()
            Button("End Terminal…") { if let id = terminals.current?.id { terminals.askEnd(id) } }
                .disabled(!terminalMenu.open)
        }
        HostCommands(hosts: hosts, state: hostMenu)
        LoreCommands(lore: lore, state: loreMenu)
        // ⌥⌘H is Lore's History while Lore is in front (macOS's Hide Others otherwise).
        CommandGroup(replacing: .appVisibility) {
            Button("Hide Ainkrad") { NSApp.hide(nil) }.keyboardShortcut("h")
            Button("Hide Others") { NSApp.hideOtherApplications(nil) }
                .keyboardShortcut(loreMenu.inFront ? nil : KeyboardShortcut("h", modifiers: [.command, .option]))
            Button("Show All") { NSApp.unhideAllApplications(nil) }
        }
    }

    /// A shell key Lore takes while it is in front: ⌥⌘T is its Today's Note there (New Terminal… elsewhere).
    private func yields(_ command: ShellShortcut) -> Bool {
        loreMenu.inFront && keys.combo(command) == LoreKey.today.combo
    }

    @ViewBuilder private func items(_ group: ShellShortcut.Group, except: [ShellShortcut] = []) -> some View {
        ForEach(ShellShortcut.allCases.filter { $0.group == group && !except.contains($0) }, id: \.self) { item($0) }
    }

    private func item(_ command: ShellShortcut, title: String? = nil) -> some View {
        Button(title ?? command.title) { shell.run(command) }
            .keyboardShortcut(command.outsideText || yields(command) ? nil : keys.combo(command)?.shortcut)
            // A modal holds the window until it closes; ⌘W still reaches it, to close it.
            .disabled(locked || (shell.modalOpen && command != .closeWindow))
    }
}

/// Loops rest while the window can't be seen. A background copy is never on screen: its loops follow `hide:` and
/// `unhide:` from the debug channel instead, so it measures like a window in front.
private struct LoopsFollow: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        if MainWindow.background {
            content.corePausesLoops(PreviewSeen.shared.hidden)
        } else {
            content.coreLoopsFollowWindow()
        }
        #else
        content.coreLoopsFollowWindow()
        #endif
    }
}
