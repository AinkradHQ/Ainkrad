import AppKit
import Foundation
import LocalAuthentication
import Observation

/// When Ainkrad locks itself (Settings → Lock).
enum LockWhen: String, CaseIterable, Sendable {
    /// At launch, and when the Mac sleeps or its screen locks.
    case macLocks
    /// As `macLocks`, and when Ainkrad comes back after `LockModel.awayLimit` in the background.
    case alsoAway
    case never

    static let key = "lockWhen"
}

/// The lock screen (E2-3, mockup `Designs/rebuild/lock/index.html` v2): like the Mac's own, it opens with no button
/// first. Touch ID listens the moment it shows (in the screen, not a system sheet), and typing goes straight into the
/// password field. Local only: Core isn't involved, and sessions keep running.
@MainActor @Observable
final class LockModel {
    enum State: Equatable {
        case open
        case locked
        /// Accepted: the check shows, then the lock lifts.
        case opening
    }

    enum Problem: Equatable {
        case notRecognised
        case wrongPassword
        case touchIDOff
    }

    static let awayLimit: Duration = .seconds(15 * 60)

    private(set) var state: State = .open
    var password = "" { didSet { if !password.isEmpty, problem == .wrongPassword { problem = nil } } }
    private(set) var problem: Problem?
    /// Each refused finger: the sensor nudges.
    private(set) var refusedFingers = 0
    /// Each wrong password: the field nudges.
    private(set) var wrongPasswords = 0
    /// The context the sensor's view shows and the finger is read into; a new one for each read.
    private(set) var reader: LAContext?
    private(set) var hasSensor = true
    /// A typed password is being checked: the field waits.
    private(set) var checking = false
    /// Ainkrad is the app in front: Touch ID listens only then.
    private(set) var inFront = NSApplication.shared.isActive
    /// Counts the Mac waking or its screen unlocking: Touch ID starts listening again each time, as macOS ends a read
    /// when the Mac sleeps without Ainkrad leaving the front.
    private(set) var wakes = 0

    @ObservationIgnored private let auth: any Authenticator
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var leftAt: ContinuousClock.Instant?
    @ObservationIgnored private let clock = ContinuousClock()
    /// How long the check shows before the lock lifts.
    @ObservationIgnored var openingPause: Duration = .milliseconds(550)
    /// The first wait before reading again after macOS ended a read; it doubles, up to five seconds.
    @ObservationIgnored var retryPause: Duration = .milliseconds(500)
    /// A debug screenshot launch: no sensor read, no password check.
    @ObservationIgnored private var previewing = false

    var locked: Bool { state != .open }

    /// Settings → Lock → Use Touch ID: off, the lock screen asks for the Mac password only.
    var useTouchID: Bool { Prefs.useTouchID.read(defaults) }

    var when: LockWhen {
        get { defaults.string(forKey: LockWhen.key).flatMap(LockWhen.init) ?? .macLocks }
        set { defaults.set(newValue.rawValue, forKey: LockWhen.key) }
    }

    /// Locked from the start when the lock is on: nothing shows before it.
    init(auth: any Authenticator = MacAuthenticator(), defaults: UserDefaults = .standard) {
        self.auth = auth
        self.defaults = defaults
        lock()
    }

    /// Locks, unless the lock is off or this Mac isn't paired yet (Setup shows, and there's nothing to keep). Already
    /// locked, it changes nothing: the read waiting for a finger keeps its view.
    func lock() {
        guard state != .locked, when != .never, defaults.string(forKey: CoreAccount.endpointKey) != nil else { return }
        state = .locked
        password = ""
        problem = nil
        reader = nil
    }

    /// Reads fingers until one is accepted, the lock lifts or listening stops; the lock screen runs it while it shows
    /// and Ainkrad is in front.
    func listen() async {
        guard !previewing else { return }
        hasSensor = auth.hasSensor() && useTouchID
        var pause = retryPause
        defer { if state == .locked { reader = nil } }
        while state == .locked, hasSensor, problem != .touchIDOff, !Task.isCancelled {
            let context = LAContext()
            reader = context
            // Let the sensor's view show this context before the read starts.
            try? await Task.sleep(for: .milliseconds(150))
            // Listening stopped mid-read (Ainkrad went to the background): end the read. Only then: a context that
            // answered is left alone, as invalidating it while its view finishes left the window ignoring clicks.
            // LAContext may be invalidated from any thread.
            nonisolated(unsafe) let reading = context
            let result = await withTaskCancellationHandler {
                await auth.readFinger(context)
            } onCancel: {
                reading.invalidate()
            }
            guard state == .locked else { return }
            switch result {
            case .accepted:
                await open(byFinger: true)
                return
            case .refused:
                refusedFingers += 1
                problem = .notRecognised
            case .lockedOut:
                problem = .touchIDOff
            case .interrupted:
                // The finished read's view would stay blank: show the fingerprint until the next read starts.
                reader = nil
                try? await Task.sleep(for: pause)
                pause = min(pause * 2, .seconds(5))
                hasSensor = auth.hasSensor() && useTouchID
            case .stopped:
                return
            }
        }
    }

    /// Return in the password field.
    func submit() async {
        guard state == .locked, !password.isEmpty, !checking else { return }
        checking = true
        defer { checking = false }
        let typed = password
        if await auth.checkPassword(typed) {
            await open(byFinger: false)
        } else {
            password = ""
            wrongPasswords += 1
            problem = .wrongPassword
        }
    }

    /// Accepted: the check shows, then the lock lifts. The sensor's view stays until the lock is gone, so the system
    /// finishes with it in place.
    private func open(byFinger: Bool) async {
        // Opened by the password: end the read still waiting for a finger, while its view is still there.
        if !byFinger { reader?.invalidate() }
        password = ""
        problem = nil
        state = .opening
        try? await Task.sleep(for: openingPause)
        guard state == .opening else { return }
        state = .open
        reader = nil
    }

    /// The Mac woke or its screen unlocked: while locked, Touch ID listens again.
    func macWoke() {
        if state == .locked { wakes += 1 }
    }

    /// Ainkrad went to the background.
    func appLeft() {
        inFront = false
        leftAt = clock.now
    }

    /// Ainkrad came back: after a long time away, it locks (`alsoAway`).
    func appReturned() {
        inFront = true
        if problem == .notRecognised { problem = nil }
        defer { leftAt = nil }
        guard when == .alsoAway, let leftAt, clock.now - leftAt >= Self.awayLimit else { return }
        lock()
    }

    /// Locks when the Mac sleeps or its screen locks, and follows Ainkrad going to the background and back, for as long
    /// as the app runs.
    func watchTheMac() async {
        let workspace = NSWorkspace.shared.notificationCenter
        let screen = DistributedNotificationCenter.default()
        let app = NotificationCenter.default
        async let sleeps: Void = follow(workspace, NSWorkspace.willSleepNotification) { $0.lock() }
        async let screenLocks: Void = follow(screen, .init("com.apple.screenIsLocked")) { $0.lock() }
        async let leaves: Void = follow(app, NSApplication.didResignActiveNotification) { $0.appLeft() }
        async let returns: Void = follow(app, NSApplication.didBecomeActiveNotification) { $0.appReturned() }
        async let wakes: Void = follow(workspace, NSWorkspace.didWakeNotification) { $0.macWoke() }
        async let screenUnlocks: Void = follow(screen, .init("com.apple.screenIsUnlocked")) { $0.macWoke() }
        _ = await (sleeps, screenLocks, leaves, returns, wakes, screenUnlocks)
    }

    private func follow(
        _ center: NotificationCenter, _ name: Notification.Name, _ act: @MainActor (LockModel) -> Void
    ) async {
        for await _ in center.notifications(named: name).map({ _ in () }) { act(self) }
    }
}

#if DEBUG
extension LockModel {
    /// For `-shellPreview`: open, or with `-lockPreview listening|refused|wrong|nosensor|opening` the lock screen, with
    /// no sensor read or password.
    func preview(_ look: String?) {
        previewing = true
        guard let look else {
            state = .open
            return
        }
        state = look == "opening" ? .opening : .locked
        hasSensor = look != "nosensor"
        switch look {
        case "refused": problem = .notRecognised
        case "wrong": problem = .wrongPassword
        default: break
        }
    }
}
#endif
