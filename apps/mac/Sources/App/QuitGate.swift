import AinkradUI
import AppKit
import Observation

/// Quitting goes through `QuitCoordinator`: ⌘Q, the app menu's Quit and the Dock's all reach
/// `applicationShouldTerminate`.
final class QuitGate: NSObject, NSApplicationDelegate {
    @MainActor static let coordinator = QuitCoordinator()

    #if DEBUG
    /// A background copy hides before its first window can show (`MainWindow.keepHidden`).
    func applicationWillFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { if MainWindow.background { MainWindow.keepHidden(nil) } }
    }
    #endif

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { Self.coordinator.shouldTerminate() }
    }

    /// SIGTERM goes through the quit flow without the question (`terminateWithoutAsking`), instead of ending the process
    /// where it stands: Lore's last typing still reaches Core.
    @MainActor static func handleTerminateSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { coordinator.terminateWithoutAsking() } }
        source.resume()
        terminateSignal = source
    }

    @MainActor private static var terminateSignal: (any DispatchSourceSignal)?
}

/// Quitting, as the old app did it: "Quit Ainkrad?" first (Settings → General → Confirm before quitting), then only
/// what can't wait: Lore's typing the page still holds and saves on their way to Core, for at most `limit` (what isn't
/// saved by then stays on disk for the next launch). With nothing to ask and nothing waiting, the answer is
/// `.terminateNow`, at once.
@MainActor @Observable
final class QuitCoordinator {
    /// "Quit Ainkrad?" is up.
    private(set) var asking = false
    /// Its "Don't ask again" box: here, so Return quits with the same answer as the button.
    var dontAskAgain = false

    @ObservationIgnored var defaults: UserDefaults = .standard
    /// What must finish before quitting, or nil when nothing waits (asked at once, never awaited to find out).
    @ObservationIgnored var pendingWork: @MainActor () -> (@MainActor () async -> Void)? = { nil }
    /// Whether there is a window on screen to ask in (not while Ainkrad is hidden, or the Mac logs out or shuts down).
    @ObservationIgnored var canAsk: @MainActor () -> Bool = { false }
    /// Delivers a deferred answer (`NSApplication.reply(toApplicationShouldTerminate:)`).
    @ObservationIgnored var reply: @MainActor (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }
    /// The longest quitting waits for pending work.
    @ObservationIgnored var limit: TimeInterval = 1
    /// A deferred answer is owed (asked, or waiting for work).
    @ObservationIgnored private var owed = false
    @ObservationIgnored private var keys: Any?
    /// Esc's closer on the app's one Esc owner while asking.
    @ObservationIgnored private var escape: Int?
    /// The next quit doesn't ask (SIGTERM).
    @ObservationIgnored var skipAsking = false
    /// Puts the question on screen (true) or takes it away: a panel above the window and its sheets (`QuitPanel`).
    @ObservationIgnored var show: @MainActor (Bool) -> Void = { _ in }

    func shouldTerminate() -> NSApplication.TerminateReply {
        // A quit while one is still unanswered (⌘Q again, the Dock, the menu): AppKit is already waiting for that reply,
        // so this one is cancelled. Answering `.terminateLater` again made AppKit wait for a second reply that never came,
        // with the full-screen window taking no clicks: the app, and the Mac in front of it, looked frozen. While
        // asking it still means Quit: answered on the next run loop turn, never inside this call. (A log out that lands
        // here is told "cancelled", but the owed reply still quits within `limit`.)
        if owed {
            if asking {
                RunLoop.main.perform(inModes: [.common]) { [weak self] in MainActor.assumeIsolated { self?.quit() } }
            }
            return .terminateCancel
        }
        if Prefs.confirmQuit.read(defaults), canAsk(), !skipAsking {
            ask()
            return .terminateLater
        }
        guard let work = pendingWork() else { return .terminateNow }
        owed = true
        wait(for: work)
        return .terminateLater
    }

    /// Quit: the button, Return, or ⌘Q again. Pending work is looked at now, after the question.
    func quit() {
        guard asking else { return }
        stopAsking()
        if dontAskAgain { defaults.set(false, forKey: Prefs.confirmQuit.key) }
        if let work = pendingWork() { wait(for: work) } else { answer(true) }
    }

    /// Cancel, Esc, or a click beside the dialog: Ainkrad keeps running, the keyboard back where it was.
    func cancel() {
        guard asking else { return }
        stopAsking()
        answer(false)
    }

    /// A key while asking, from wherever the keyboard is (the note's page, a terminal): Return and Enter quit, ⌘Q quits
    /// (by its letter, or by the Q key's code when the input source types no Latin letter there, as Arabic types "ض";
    /// never by the code alone, which is A on AZERTY).
    /// True when it was taken. Esc is the app's one Esc owner's (`CoreEscape`, pushed while asking); other keys go on:
    /// Tab and Space reach the dialog's box.
    func answer(keyCode: UInt16, characters: String?, command: Bool) -> Bool {
        guard asking else { return false }
        switch keyCode {
        case Self.returnKey, Self.enterKey: quit()
        default:
            let letter = characters?.lowercased()
            guard command, letter == "q" || (keyCode == Self.qKey && letter?.first?.isASCII != true) else {
                return false
            }
            quit()
        }
        return true
    }

    static let returnKey: UInt16 = 36
    static let enterKey: UInt16 = 76
    static let qKey: UInt16 = 12

    /// The Mac or a script asked the process to end (SIGTERM, as `ak mac release` and `ak dev mac` relaunch a copy):
    /// quit without asking, still waiting for Lore's typing and saves on their way.
    func terminateWithoutAsking() {
        skipAsking = true
        NSApp.terminate(nil)
    }

    private func ask() {
        owed = true
        dontAskAgain = false
        asking = true
        show(true)
        // Any window: the question is the app's, wherever the keyboard is.
        escape = CoreEscape.shared.push(
            { [weak self] in
                self?.cancel()
                return true
            }, window: nil)
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let taken = MainActor.assumeIsolated {
                self?.answer(
                    keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                    command: event.modifierFlags.contains(.command)) ?? false
            }
            return taken ? nil : event
        }
    }

    private func stopAsking() {
        asking = false
        show(false)
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        if let escape { CoreEscape.shared.remove(escape) }
        escape = nil
    }

    private func wait(for work: @escaping @MainActor () async -> Void) {
        Task { [weak self] in
            await work()
            self?.answer(true)
        }
        // A run-loop timer, not a task: AppKit's quit loop runs no tasks while a main-queue block called terminate, but
        // it runs timers.
        let timer = Timer(timeInterval: limit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.answer(true) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func answer(_ quit: Bool) {
        guard owed else { return }
        owed = false
        reply(quit)
    }
}
