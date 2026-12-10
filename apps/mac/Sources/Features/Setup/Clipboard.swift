import AppKit

/// The general pasteboard, watched for text while Setup shows. It reads only when the clipboard changed, and respects
/// the person's paste privacy setting (macOS 15.4+): never when denied, and when macOS would ask, only once the system
/// sees a link on it, so a copied paragraph never brings up the prompt.
enum Clipboard {
    /// The clipboard's text each time it changes (and once at the start), until the task is cancelled.
    static func links() -> AsyncStream<String?> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                var seen = -1
                while !Task.isCancelled {
                    let board = NSPasteboard.general
                    if board.changeCount != seen {
                        seen = board.changeCount
                        if await mayRead(board) { continuation.yield(board.string(forType: .string)) }
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @MainActor private static func mayRead(_ board: NSPasteboard) async -> Bool {
        guard board.types?.contains(.string) == true else { return false }
        guard #available(macOS 15.4, *) else { return true }
        switch board.accessBehavior {
        case .alwaysDeny: return false
        case .ask: return await seesALink()
        default: return true
        }
    }

    /// Asks the system whether the clipboard holds a link, without reading it (no prompt). The pasteboard is fetched
    /// here, off the main actor, so it is never sent across.
    @available(macOS 15.4, *)
    private nonisolated static func seesALink() async -> Bool {
        let found = try? await NSPasteboard.general.detectedPatterns(for: [
            \NSPasteboard.DetectedValues.links, \.probableWebURL,
        ])
        return found?.isEmpty == false
    }
}
