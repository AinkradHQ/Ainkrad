#if DEBUG
import AppKit

/// Debug builds only: writes the main window to a PNG when asked, so a test copy left in the background (or on another
/// Space, where `screencapture -l` can't reach it) can still be looked at: post the distributed notification
/// `io.ainkrad.snapshot.<pid>` with the PNG's path as its object: one copy answers when several run. Posting
/// `io.ainkrad.run.<pid>` with a `ShellShortcut` name (`goProjects`, `newProject`, `cycleWidth`) runs that command, so a
/// walk can move the copy without bringing it to the front. `io.ainkrad.debug.<pid>` takes `project:<name>`,
/// `section:<overview|sessions|branches|settings>`, `theme:<night|day|system>`, `session:<title>`, `list:` (⌃⌘S), and in New Project `pick:<owner/repo>` and `confirm:`.
enum DebugSnapshot {
    @MainActor static func listen(_ shell: ShellModel, projects: ProjectsModel, sessions: SessionsModel) {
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
                case "project": projects.open = projects.stores.projects.records.first { $0.name == value }?.id
                case "section":
                    let all: [String: ProjectSection] = [
                        "overview": .overview, "sessions": .sessions, "branches": .branches, "settings": .settings,
                    ]
                    if let section = all[value] { projects.page.section = section }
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

    @MainActor private static func write(to path: String) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 300 }),
            let view = window.contentView?.superview ?? window.contentView,
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
