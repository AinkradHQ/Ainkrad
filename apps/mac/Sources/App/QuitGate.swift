import AppKit

/// Asks the app to finish what can't wait before it quits: Lore's typing the page still holds (250 ms) and saves on
/// their way to Core. At most `limit`, so a Core that doesn't answer never keeps Ainkrad from quitting (what isn't saved
/// stays on disk for the next launch).
final class QuitGate: NSObject, NSApplicationDelegate {
    @MainActor static var beforeQuit: (@MainActor () async -> Void)?
    static let limit = Duration.seconds(2)

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard let work = Self.beforeQuit else { return .terminateNow }
            var replied = false
            let reply = {
                guard !replied else { return }
                replied = true
                sender.reply(toApplicationShouldTerminate: true)
            }
            Task { @MainActor in
                await work()
                reply()
            }
            Task { @MainActor in
                try? await Task.sleep(for: Self.limit)
                reply()
            }
            return .terminateLater
        }
    }
}
