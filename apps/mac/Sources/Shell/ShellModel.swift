import AinkradUI
import Foundation
import Observation

/// The Core link as the top bar's Core icon shows it.
enum CoreLink: Equatable, Sendable {
    case notConnected, connected, reconnecting, updateCore

    var label: String {
        switch self {
        case .notConnected: "Not connected"
        case .connected: "Connected"
        case .reconnecting: "Reconnecting…"
        case .updateCore: "Update Core"
        }
    }
}

/// A window on its way somewhere: `translation` moves it under the pointer, `location` finds where it would land.
struct WindowDrag: Equatable, Sendable {
    let app: AppWindow
    var translation: CGSize
    var location: CGPoint
}

/// The top bar's status icons, each opening its dropdown.
enum StatusMenu: String, CaseIterable, Sendable { case machines, running, asks, core }

/// The shell's state: where the person is, what is open, and the live counts. Every count is optional: nil means
/// nobody knows yet (no Core, no store), and the item that shows it hides. The stores (E2-2, E2-4) fill them; there
/// is no sample data outside the debug `-shellPreview` launch argument.
@MainActor @Observable
final class ShellModel {
    /// Where the shell's preferences live: read at each use, so a change applies the next time. Tests pass their own.
    @ObservationIgnored let defaults: UserDefaults
    /// Which Settings page and tab show, wherever Settings open.
    let settings: SettingsNavigator

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = SettingsNavigator(defaults: defaults)
    }
    /// The screen asked for while the shell was locked, opened when it unlocks.
    @ObservationIgnored private var heldWindow: AppWindow?
    /// A modal is up (`coreModalHost`): the strip's keys and swipes wait for it.
    var modalOpen = false
    /// The window is in full screen: the top bar holds the system's lights (`FullScreenLights`). Set by the top bar.
    var fullScreen = false
    /// No Core yet: Setup covers the screen and every command, key and swipe waits (`SetupModel.visible`).
    var locked = false {
        didSet {
            guard locked else {
                // A screen asked for while it was held (Go → AI Sessions at launch, under the lock) opens now.
                if let window = heldWindow {
                    heldWindow = nil
                    open(window)
                }
                return
            }
            settingsOpen = false
            launcherOpen = false
            openMenu = nil
        }
    }
    /// Settings shown as the overlay over the screen (the default way to open them).
    var settingsOpen = false { didSet { if settingsOpen { openMenu = nil } } }
    /// The desktop and the open windows. `route` is the focused window, or `.home` for the desktop. Every launch
    /// starts on the empty desktop: no window comes back.
    var strip = Strip() {
        didSet {
            if !names.isEmpty { names = names.filter { strip.openApps.contains($0.key) } }
            // The offer to undo a moved window ends once the windows are arranged again.
            if let tileUndo, toast?.id == tileUndo.toast, oldValue.columns != strip.columns { toast = nil }
        }
    }
    /// The moved-window toast on show (`tiles`): which window was acted on and the strip its Undo puts back.
    @ObservationIgnored var tileUndo: (toast: UUID, app: AppWindow, before: Strip)?
    /// The names given to windows (double-click a tab); a window keeps its name until it closes.
    private(set) var names: [AppWindow: String] = [:]

    /// A window's name on its tab: the one given to it, else its app's ("Terminals 2").
    func title(_ window: AppWindow) -> String { names[window] ?? window.title }

    /// Names an open window; a blank name gives back its app's. A window closed mid-rename keeps no name, so the next
    /// window with its number starts plain.
    func rename(_ window: AppWindow, to name: String) {
        guard strip.openApps.contains(window) else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        names[window] = name.isEmpty || name == window.title ? nil : name
    }
    var route: Route { strip.focused?.app ?? .home }
    var launcherOpen = false { didSet { if launcherOpen { openMenu = nil } } }
    /// The status dropdown that is open, if any: one at a time.
    var openMenu: StatusMenu? { didSet { if openMenu != nil { launcherOpen = false } } }
    var toast: ToastItem?
    /// A window being dragged by its tab (or ⌥ on the window): how far it has moved and where the pointer is, in the
    /// strip's space.
    var drag: WindowDrag?
    /// The strip's size, for working out where a drag would land. Set by the strip view as it lays out.
    @ObservationIgnored var stripSize = CGSize.zero

    var asks: [ShellItem]?
    /// How many AI Sessions finished their turn and wait for a look: the desktop says so.
    var ready = 0
    var running: [ShellItem]?
    var projects: [ShellItem]?
    var hosts: [ShellItem]?
    var machinesOnline: Int?
    var machinesTotal: Int?
    /// Bumped by New AI Session; the AI Sessions window answers with its start screen.
    private(set) var newSessionRequest = 0
    /// The AI Sessions window that answers it: the one New AI Session brought forward, never every window.
    private(set) var newSessionWindow: AppWindow?
    /// Bumped by New Project…: Projects answers it by opening its sheet.
    private(set) var newProjectRequest = 0
    /// Bumped by Add Machine…: Machines answers it by opening its sheet.
    private(set) var addMachineRequest = 0
    /// Bumped by Add Host…: Hosts answers it by opening its sheet.
    private(set) var addHostRequest = 0
    /// Answers an AI Session's open question (its id, the request's id, allow or reject), returning why it failed; set by the app.
    @ObservationIgnored var answerAsk: (@MainActor (String, String, Bool) async -> String?)?
    /// The requests whose answer is on its way: one answer each, and their buttons wait.
    private(set) var answering: Set<String> = []
    /// Makes a terminal at once (false) or opens the New Terminal sheet (true); set by the app.
    @ObservationIgnored var newTerminal: (@MainActor (Bool) -> Void)?
    /// Opens one AI Session; set by the app.
    @ObservationIgnored var openSession: (@MainActor (String) -> Void)?
    /// Puts one waiting decision in view in Decisions; set by the app.
    @ObservationIgnored var showDecision: (@MainActor (String) -> Void)?
    /// Opens Machines on one machine's page, or on the map when nil; set by the app. Every "no agent ready" button
    /// goes there, where a machine installs its agents.
    @ObservationIgnored var openMachine: (@MainActor (String?) -> Void)?
    /// Connects to a host; set by the app.
    @ObservationIgnored var connectHost: (@MainActor (String) -> Void)?
    /// Does something in Lore (it is in front by then); set by the app.
    @ObservationIgnored var loreAction: (@MainActor (ShellAction.Lore) -> Void)?
    /// Says the person is away, or back; set by the app.
    @ObservationIgnored var toggleAway: @MainActor () -> Void = {}
    /// ⌘N in Decisions while its Models side shows adds a model: whether it took the key; set by the app.
    @ObservationIgnored var addDecisionModel: @MainActor () -> Bool = { false }
    var link: CoreLink = .notConnected
    /// The Core's name, address and version for the Core menu; each row hides while unknown.
    var coreName: String?
    var coreAddress: String?
    var coreVersion: String?

    /// Shows a screen: the desktop, an open window, or a new window for an app that is not open.
    /// Settings open as the overlay unless the person chose a window for them.
    func go(_ route: Route) { open(window(for: route)) }

    /// Shows one window, opening it when it isn't on the strip (a terminal popped out to the first Terminals window).
    func open(_ window: AppWindow) {
        guard !locked else {
            heldWindow = window
            return
        }
        launcherOpen = false
        openMenu = nil
        if window.app == .settings, SettingsPlace(defaults) == .overlay {
            settingsOpen = true
            return
        }
        settingsOpen = false
        tiles(acting: window, stays: true) { $0.open(window) }
    }

    /// The window `go` shows for `route`: the focused one when it is that app's, else its first open window, else its
    /// first. What opens there (a terminal, a session) goes to that window's model (`AppWindows`).
    func window(for route: Route) -> AppWindow {
        if let focused = strip.focused, focused.app == route { return focused }
        return strip.columns.lazy.flatMap(\.apps).first { $0.app == route } ?? AppWindow(route)
    }

    /// New Window (⇧⌘N): another window of the focused app, when it has them (Terminals, AI Sessions), on the screen
    /// in view, empty until you open something in it.
    func newWindow() {
        guard !locked, !modalOpen else { return }
        guard route.hasWindows else { return say("New Tile works in Terminals and AI Sessions") }
        settingsOpen = false
        launcherOpen = false
        openMenu = nil
        let window = strip.newWindow(of: route)
        tiles(acting: window, stays: true) { $0.open(window) }
    }

    /// ⌘,: opens Settings, or closes them when they are already in front (the overlay, or their focused window).
    func toggleSettings() {
        if settingsOpen {
            settingsOpen = false
        } else if route == .settings {
            close(AppWindow(.settings))
        } else {
            go(.settings)
        }
    }

    /// The overlay's "Open in a tile": Settings move onto the strip this once.
    func openSettingsWindow() {
        settingsOpen = false
        tiles(acting: AppWindow(.settings), stays: true) { $0.open(AppWindow(.settings)) }
    }

    /// The Settings window's "Show over the screen": Settings leave the strip and open as the overlay this once.
    func showSettingsOverScreen() {
        strip.close(AppWindow(.settings))
        settingsOpen = true
    }

    /// ⌘W: the Settings overlay first; in Terminals with a terminal open, detaches it (it keeps running, as closing a
    /// tab does in Terminal.app); else the focused window.
    func closeFront() {
        if modalOpen {
            // ⌘W closes the modal first, as it closed a sheet, before the screen that asked for it.
            CoreEscape.shared.handle()
        } else if settingsOpen {
            settingsOpen = false
        } else if route == .terminals, stripInFront, detachTerminal?() == true {
            return
        } else if let window = strip.focused {
            strip.close(window)
        }
    }

    /// Detaches the open terminal, true when there was one; set by the app.
    @ObservationIgnored var detachTerminal: (@MainActor () -> Bool)?

    func close(_ window: AppWindow) { strip.close(window) }

    /// Nothing covers the strip: no Settings overlay, no launcher. Only then do the screen keys and swipes move it.
    var stripInFront: Bool { !locked && !settingsOpen && !launcherOpen && !modalOpen }

    /// A screen's own shortcuts act only while its window is the focused one and nothing covers the strip.
    func takesKeys(_ screen: Route) -> Bool { route == screen && stripInFront }

    /// The same for one window of an app that has several (Terminals, AI Sessions).
    func takesKeys(_ window: AppWindow) -> Bool { strip.focused == window && stripInFront }

    /// The desktop is on screen (or a tile of the overview) and nothing covers it: its greeting shows.
    var desktopInFront: Bool { (route == .home || strip.overview) && !settingsOpen }

    /// A whole screen right (+1) or left (-1), when the strip is in front.
    func step(_ delta: Int) { arrange { $0.step(delta) } }

    /// ⌘← ⌘→: the window before or after.
    func focusNext(_ delta: Int) { arrange { $0.focusNext(delta) } }

    /// ⌘R: the focused window's next width.
    func cycleWidth() { arrangeFocused(stays: true) { strip, _ in strip.cycleWidth() } }

    /// ⌃⌘← ⌃⌘→: the focused window moves to the screen before or after; past either end, to a new one.
    func moveToScreen(_ delta: Int) { arrangeFocused { $0.moveToScreen($1, by: delta) } }

    /// ⌥⌘← ⌥⌘→: the focused window one place left or right; a stacked one steps out of its stack on that side.
    func moveWindow(_ delta: Int) { arrangeFocused { $0.shift($1, by: delta) } }

    /// ⌥⌘↓: the focused window stacks under the window beside it (left, or right for the first).
    func stackWindow() { arrangeFocused { $0.stackBeside($1) } }

    /// ⌥⌘↑: the focused window leaves its stack for a column of its own, just right of it.
    func unstackWindow() { arrangeFocused { $0.unstack($1) } }

    /// ⌃⌘N: the focused window gets a screen of its own, at the end.
    func moveToNewScreen() { arrangeFocused { $0.moveToNewScreen($1) } }

    /// ⌥⇧⌘M, A, N, C: a status menu of the top bar, or closes it.
    func toggleMenu(_ menu: StatusMenu) {
        settingsOpen = false
        openMenu = openMenu == menu ? nil : menu
    }

    /// ⌘/: Settings at their Keyboard page.
    func showKeyboardShortcuts() { showSettings(.keyboard) }

    /// Opens Settings on a page; already up as the overlay, only the page changes.
    func showSettings(_ page: SettingsPage, tab: SettingsTab? = nil) {
        settings.open(page, tab: tab)
        if !settingsOpen { go(.settings) }
    }

    /// Every command, from the menu bar, the keys (`ShellKeys`) or the launcher.
    func run(_ command: ShellShortcut) {
        guard !locked else { return }
        if let route = command.route {
            command == .settings ? toggleSettings() : go(route)
            return
        }
        switch command {
        // In Lore, ⌘K is its own: go to a note, search, create one.
        case .goTo: if takesKeys(.lore) { loreAction?(.palette) } else { launcherOpen.toggle() }
        // ⌘N in Hosts adds a host (the mockup), in Lore a note; File's item says so there.
        case .newSession:
            if takesKeys(.lore) {
                loreAction?(.newNote)
            } else if !(takesKeys(.decisions) && addDecisionModel()) {
                perform(takesKeys(.hosts) ? .addHost : .newSession)
            }
        case .newSessionAdvanced: perform(.newSessionAdvanced)
        case .newProject: perform(.newProject)
        case .addMachine: perform(.addMachine)
        case .newTerminal: perform(.newTerminal)
        case .newTerminalAdvanced: perform(.newTerminalAdvanced)
        case .addHost: perform(.addHost)
        case .keyboardShortcuts: if takesKeys(.lore) { loreAction?(.shortcuts) } else { showKeyboardShortcuts() }
        case .away: toggleAway()
        case .showMachines: toggleMenu(.machines)
        case .showRunning: toggleMenu(.running)
        case .showNotifications: toggleMenu(.asks)
        case .showCore: toggleMenu(.core)
        case .newWindow: newWindow()
        case .closeWindow: closeFront()
        case .nextWindow: focusNext(1)
        case .previousWindow: focusNext(-1)
        case .cycleWidth: cycleWidth()
        case .fullScreen: toggleZoom()
        case .overview: toggleOverview()
        case .moveWindowLeft: moveWindow(-1)
        case .moveWindowRight: moveWindow(1)
        case .stackWindow: stackWindow()
        case .unstackWindow: unstackWindow()
        case .nextScreen: step(1)
        case .previousScreen: step(-1)
        case .moveToNextScreen: moveToScreen(1)
        case .moveToPreviousScreen: moveToScreen(-1)
        case .moveToNewScreen: moveToNewScreen()
        case .settings, .goDesktop, .goSessions, .goProjects, .goMachines, .goTerminals, .goHosts, .goLore,
            .goDecisions, .goBrain:
            break
        }
    }

    /// ⌘F: full screen for the focused window's screen, or back.
    func toggleZoom() { arrange { $0.toggleZoom() } }

    /// ⌘O: the whole strip, or back.
    func toggleOverview() { arrange { $0.toggleOverview() } }

    /// Esc on the strip: leaves full screen, then the overview. False when there was nothing to leave (or a dropdown is
    /// open: Esc closes that first).
    func back() -> Bool {
        guard stripInFront, openMenu == nil else { return false }
        return strip.back()
    }

    /// Shows a window that is already on the strip, or the desktop for nil: a tab click, a click on a window, a pick in
    /// the overview. Unlike `go`, Settings stay in their window here.
    func focusWindow(_ app: AppWindow?) {
        arrange { $0.focus(app) }
    }

    // MARK: Dragging

    /// Where the window being dragged would land; nil floats it back.
    var dropTarget: StripLayout.DropTarget? {
        drag.flatMap { StripLayout(size: stripSize, strip: strip).target(at: $0.location, dragging: $0.app) }
    }

    /// Windows can be dragged: more than one is open and nothing fills the screen. In the overview a drag can also
    /// take a window to another screen, or to a new one.
    var canDrag: Bool { stripInFront && strip.zoomed == nil && strip.openApps.count > 1 }

    /// The pointer moved while dragging `app`.
    func dragging(_ app: AppWindow, by translation: CGSize, at location: CGPoint) {
        guard canDrag else { return }
        drag = WindowDrag(app: app, translation: translation, location: location)
    }

    /// The drag ended: the window moves or stacks where it was dropped, or floats back.
    func endDrag() {
        defer { drag = nil }
        guard let drag, let target = dropTarget else { return }
        tiles(acting: drag.app) { strip in
            switch target.action {
            case .move(let index): strip.move(drag.app, to: index)
            case .stack(let index): strip.stack(drag.app, onto: index)
            case .newScreen: strip.moveToNewScreen(drag.app)
            }
        }
    }

    /// Changes the strip's arrangement while nothing covers it; an open dropdown closes.
    private func arrange(_ change: (inout Strip) -> Void) {
        guard stripInFront else { return }
        change(&strip)
        openMenu = nil
    }

    /// `arrange` for a command on the focused window.
    private func arrangeFocused(stays: Bool = false, _ change: (inout Strip, AppWindow) -> Void) {
        guard stripInFront, let app = strip.focused else { return }
        tiles(acting: app, stays: stays) { change(&$0, app) }
        openMenu = nil
    }

    func perform(_ action: ShellAction) {
        launcherOpen = false
        switch action {
        case .newSession, .newSessionAdvanced:
            // AI Sessions picks this up and shows its start screen with the cursor in the box. The advanced item
            // opens it too: the start screen is where every choice is (project, branch, machine, agent, account,
            // mode, model), and the item answered "isn't built yet" (2027-01-01 walk).
            newSessionRequest += 1
            newSessionWindow = window(for: .sessions)
            go(.sessions)
        case .addMachine:
            addMachineRequest += 1
            go(.machines)
        case .newProject:
            newProjectRequest += 1
            go(.projects)
        case .newTerminal:
            newTerminal?(false)
            go(.terminals)
        case .newTerminalAdvanced:
            newTerminal?(true)
            go(.terminals)
        case .addHost:
            addHostRequest += 1
            go(.hosts)
        case .answer(let id, let request, let allow):
            let key = SessionsModel.askKey(id, request)
            guard answering.insert(key).inserted else { return }
            Task {
                defer { answering.remove(key) }
                if let problem = await answerAsk?(id, request, allow) {
                    toast = ToastItem(problem, kind: .info)
                } else {
                    // Only an answer that went out takes the row off: a refused or failed one still waits.
                    asks?.removeAll { $0.id == id && $0.request == request }
                    say(allow ? "Allowed once" : "Denied")
                }
            }
        case .openSession(let id):
            openSession?(id)
            // From a project it joins the project's column, not a third one (D5).
            if route == .projects, !locked, stripInFront {
                launcherOpen = false
                openMenu = nil
                settingsOpen = false
                let target = window(for: .sessions)
                tiles(acting: target, stays: true) { $0.open(target, from: AppWindow(.projects)) }
            } else {
                go(.sessions)
            }
        case .openDecision(let id):
            showDecision?(id)
            go(.decisions)
        case .connectHost(let id):
            // Connecting opens the terminal in Terminals: Hosts never comes in front on the way.
            connectHost?(id)
        case .lore(let what):
            go(.lore)
            loreAction?(what)
        }
    }

    private func say(_ message: String) { toast = ToastItem(message, kind: .info) }

    // MARK: What the shell shows

    /// The Mac account's first name, for greetings; nil when the account has none.
    static let firstName = NSFullUserName().split(separator: " ").first.map(String.init)

    /// The desktop's greeting: "Good morning", "Good afternoon" or "Good evening".
    static func greeting(_ date: Date, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
    }
}

#if DEBUG
extension ShellModel {
    /// Debug only (`-shellPreview`): made-up values so the shell can be screenshotted before the stores exist.
    func fillPreview() {
        asks = [
            ShellItem(id: "a1", title: "Edit src/routes/auth.ts", detail: "Harbor · claude · studio"),
            ShellItem(id: "a2", title: "Run npm install", detail: "Lumen · codex · linux-box"),
        ]
        running = [
            ShellItem(id: "s1", title: "Fix the login redirect", detail: "Harbor · claude"),
            ShellItem(id: "s2", title: "Add CSV export", detail: "Lumen · codex"),
            ShellItem(id: "s3", title: "Tidy the README", detail: "Atlas · claude"),
        ]
        projects = ["Harbor", "Lumen", "Atlas", "Beacon", "Quarry", "Sable"].map {
            ShellItem(id: $0.lowercased(), title: $0, detail: "example/\($0.lowercased())")
        }
        machinesOnline = 2
        machinesTotal = 3
        link = .connected
        coreName = "Home"
        coreAddress = "home-core.local:7420"
        coreVersion = "0.1.0"
    }
}
#endif
