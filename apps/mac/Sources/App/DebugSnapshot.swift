#if DEBUG
import AppKit

/// Debug builds only: writes the main window to a PNG when asked, so a test copy left in the background (or on another
/// Space, where `screencapture -l` can't reach it) can still be looked at: post the distributed notification
/// `io.ainkrad.snapshot.<pid>` with the PNG's path as its object: one copy answers when several run. An attached sheet
/// goes beside it as `<path>-sheet.png`. Posting `io.ainkrad.run.<pid>` with a `ShellShortcut` name (`goProjects`,
/// `newProject`, `cycleWidth`) runs that command, so a walk can move the copy without bringing it to the front.
/// `io.ainkrad.debug.<pid>` takes:
/// - Projects: `project:<name>`, `section:<overview|sessions|branches|settings>`, and in New Project
///   `pick:<owner/repo>` and `confirm:`.
/// - AI Sessions: `session:<title>`, `list:` (⌃⌘S).
/// - Machines: `machine:<name>` (its page; `machine:` back to the map), `select:<name>` (the panel),
///   `rename:<name>` (the inline rename), `open:addMachine`, `open:revoke:<app name>`.
/// - Settings: `settings:<page>` opens Settings on that page (`general`, `sessions`, `logins`…), `settings:` closes
///   them; `settings:login:<agent>` and `settings:github` open the login sheets; `settings:scroll:<card>` scrolls to a
///   card (`agents`, `github`, `reset`, `unlock`…).
/// - Terminals: `terminals:` (the list; `terminals:new` the sheet), `terminal:<#n|id|name>` (opens the n-th in list
///   order, or by id or name; `terminal:` back to the list), `focus:` (Focus on or off).
/// - Any screen: `theme:<night|day|system>`.
enum DebugSnapshot {
    @MainActor static func listen(
        _ shell: ShellModel, projects: ProjectsModel, sessions: SessionsModel, machines: MachinesModel,
        terminals: TerminalsModel, settings: SettingsModel
    ) {
        DistributedNotificationCenter.default().addObserver(
            forName: .init("io.ainkrad.debug.\(ProcessInfo.processInfo.processIdentifier)"), object: nil, queue: .main
        ) { note in
            guard let text = note.object as? String, let colon = text.firstIndex(of: ":") else { return }
            let (key, value) = (String(text[..<colon]), String(text[text.index(after: colon)...]))
            MainActor.assumeIsolated {
                switch key {
                case "session": sessions.selection = sessions.stores.sessions.records.first { $0.title == value }?.id
                case "list": sessions.toggleSidebar()
                case "pick": projects.draft?.pickLink(value)
                case "confirm": projects.draft?.step = .confirm
                case "open":
                    // `open:addMachine`, `open:revoke:<app name>`: show a sheet, so a snapshot can include it.
                    if value == "addMachine" {
                        shell.run(.addMachine)
                    } else if value.hasPrefix("revoke:") {
                        let name = String(value.dropFirst("revoke:".count))
                        machines.revoking = machines.devices.first { $0.name == name }
                    }
                case "machine": machines.open = machines.stores.runners.records.first { $0.name == value }?.id
                case "select": machines.selected = machines.stores.runners.records.first { $0.name == value }?.id
                case "rename": machines.renaming = machines.stores.runners.records.first { $0.name == value }
                case "project": projects.open = projects.stores.projects.records.first { $0.name == value }?.id
                case "section":
                    let all: [String: ProjectSection] = [
                        "overview": .overview, "sessions": .sessions, "branches": .branches, "settings": .settings,
                    ]
                    if let section = all[value] { projects.page.section = section }
                case "settings":
                    if value.isEmpty {
                        shell.settingsOpen = false
                    } else if value.hasPrefix("login:") {
                        settings.showLogin(LoginAgent.named(String(value.dropFirst("login:".count))))
                    } else if value == "github" {
                        settings.showGitHubLogin()
                    } else if value.hasPrefix("scroll:") {
                        shell.settings.scrollTarget = String(value.dropFirst("scroll:".count))
                    } else if let page = SettingsPage(rawValue: value) {
                        shell.settings.open(page)
                        if !shell.settingsOpen { shell.go(.settings) }
                    }
                case "terminals":
                    terminals.back()
                    shell.go(.terminals)
                    if value == "new" { terminals.showSheet() }
                case "terminal":
                    // `terminal:#2` is the second in list order; else an id, else a title.
                    let order = terminals.order
                    let item =
                        value.hasPrefix("#")
                        ? Int(value.dropFirst()).flatMap { order.indices.contains($0 - 1) ? order[$0 - 1] : nil }
                        : order.first { $0.id == value } ?? order.first { $0.title == value }
                    if let item {
                        terminals.open(item.id, fromList: false)
                    } else {
                        terminals.back()
                    }
                    shell.go(.terminals)
                case "focus":
                    if terminals.openID == nil, let first = terminals.order.first {
                        terminals.open(first.id, fromList: false)
                    }
                    terminals.toggleFocus()
                    shell.go(.terminals)
                case "theme":
                    if let theme = AppTheme(rawValue: value) {
                        UserDefaults.standard.set(theme.rawValue, forKey: AppTheme.key)
                        theme.apply()
                    }
                default: break
                }
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: .init("io.ainkrad.run.\(ProcessInfo.processInfo.processIdentifier)"), object: nil, queue: .main
        ) { note in
            guard let name = note.object as? String, let command = ShellShortcut(rawValue: name) else { return }
            MainActor.assumeIsolated { shell.run(command) }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: .init("io.ainkrad.snapshot.\(ProcessInfo.processInfo.processIdentifier)"), object: nil,
            queue: .main
        ) { note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated { write(to: path) }
        }
    }

    /// Terminal screens are AppKit views inside SwiftUI's layers, which `cacheDisplay` leaves out: each is drawn on top
    /// where it sits.
    @MainActor private static func drawTerminals(in root: NSView, onto rep: NSBitmapImageRep) {
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        for screen in views(in: root).compactMap({ $0 as? SurfaceContainer }) where !screen.isHiddenOrHasHiddenAncestor
        {
            var rect = screen.convert(screen.bounds, to: root)
            if root.isFlipped { rect.origin.y = root.bounds.height - rect.maxY }
            screen.snapshot().draw(in: rect)
        }
    }

    @MainActor private static func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }

    @MainActor private static func write(to path: String) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 300 }),
            let view = window.contentView?.superview ?? window.contentView,
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        drawTerminals(in: view, onto: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        // A sheet or child window is a window of its own: it goes beside, as `<path>-sheet.png`.
        guard let sheet = window.attachedSheet ?? window.sheets.first ?? window.childWindows?.first,
            let sheetView = sheet.contentView?.superview ?? sheet.contentView,
            let sheetRep = sheetView.bitmapImageRepForCachingDisplay(in: sheetView.bounds)
        else { return }
        sheetView.cacheDisplay(in: sheetView.bounds, to: sheetRep)
        let base = path.hasSuffix(".png") ? String(path.dropLast(4)) : path
        try? sheetRep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: base + "-sheet.png"))
    }
}
#endif
