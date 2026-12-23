import AppKit

/// The general pasteboard, watched for text while a step waits for something copied. It reads only when the clipboard
/// changed, and respects the person's paste privacy setting (macOS 15.4+): never when denied.
enum Clipboard {
    /// For Setup: the clipboard's text each time it changes (and once at the start), until the task is cancelled. When
    /// macOS would ask first, only once the system sees a link on it, so a copied paragraph never brings up the prompt.
    static func links() -> AsyncStream<String?> {
        watch(fromStart: true) { await mayRead($0) }
    }

    /// For a login's code: the clipboard's text each time it changes from now on. Never when macOS would ask first:
    /// every copy would bring up the prompt, and Paste is beside the field.
    static func copies() -> AsyncStream<String?> {
        watch(fromStart: false) { readsWithoutAsking($0) }
    }

    private static func watch(
        fromStart: Bool, mayRead: @escaping @MainActor (NSPasteboard) async -> Bool
    ) -> AsyncStream<String?> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                var seen = fromStart ? -1 : NSPasteboard.general.changeCount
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

    @MainActor private static func canRead(_ board: NSPasteboard) -> Bool {
        guard board.types?.contains(.string) == true else { return false }
        guard #available(macOS 15.4, *) else { return true }
        return board.accessBehavior != .alwaysDeny
    }

    @MainActor private static func readsWithoutAsking(_ board: NSPasteboard) -> Bool {
        guard canRead(board) else { return false }
        guard #available(macOS 15.4, *) else { return true }
        return board.accessBehavior != .ask
    }

    @MainActor private static func mayRead(_ board: NSPasteboard) async -> Bool {
        guard canRead(board) else { return false }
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
