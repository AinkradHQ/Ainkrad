#if DEBUG
import AppKit

/// Debug builds only: writes the main window to a PNG when asked, so a test copy left in the background (or on another
/// Space, where `screencapture -l` can't reach it) can still be looked at: post the distributed notification
/// `io.ainkrad.snapshot.<pid>` with the PNG's path as its object: one copy answers when several run. Posting
/// `io.ainkrad.run.<pid>` with a `ShellShortcut` name (`goProjects`, `newProject`, `cycleWidth`) runs that command, so a
/// walk can move the copy without bringing it to the front.
enum DebugSnapshot {
    @MainActor static func listen(_ shell: ShellModel) {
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
