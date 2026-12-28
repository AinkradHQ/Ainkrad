import Foundation
import LocalAuthentication
import Testing

@testable import AinkradMac

/// The lock: when it closes, and how Touch ID and the password open it.
@MainActor
struct LockTests {
    let scratch = Scratch()

    private func make(fingers: [FingerResult] = [], password: String = "sam", paired: Bool = true) -> (
        LockModel, FakeAuth
    ) {
        if paired { scratch.defaults.set("https://home.example", forKey: CoreAccount.endpointKey) }
        let auth = FakeAuth(fingers: fingers, password: password)
        let lock = LockModel(auth: auth, defaults: scratch.defaults)
        lock.openingPause = .zero
        return (lock, auth)
    }

    @Test func itStartsLockedOnlyWhenPairedAndOn() {
        #expect(make().0.locked)
        let fresh = Scratch()
        #expect(!LockModel(auth: FakeAuth(), defaults: fresh.defaults).locked)
        fresh.defaults.set("https://home.example", forKey: CoreAccount.endpointKey)
        fresh.defaults.set(LockWhen.never.rawValue, forKey: LockWhen.key)
        #expect(!LockModel(auth: FakeAuth(), defaults: fresh.defaults).locked)
    }

    @Test func aRefusedFingerKeepsListeningUntilOneIsAccepted() async {
        let (lock, auth) = make(fingers: [.refused, .refused, .accepted])
        await lock.listen()
        #expect(!lock.locked)
        #expect(lock.refusedFingers == 2)
        #expect(auth.reads == 3)
        #expect(lock.problem == nil)
    }

    @Test func lockingAgainWhileLockedChangesNothing() async {
        let (lock, _) = make(fingers: [.refused])
        await lock.listen()
        lock.password = "sa"
        lock.lock()  // the Mac sleeps while the lock shows
        #expect(lock.password == "sa")
        #expect(lock.problem == .notRecognised)
    }

    @Test func aReadMacOSEndedIsReadAgainAndNeverLeftBlank() async {
        let (lock, auth) = make(fingers: [.interrupted, .interrupted, .accepted])
        lock.retryPause = .zero
        await lock.listen()
        #expect(!lock.locked)
        #expect(auth.reads == 3)
    }

    @Test func aStoppedReadLeavesNoBlankSensorAndWakingListensAgain() async {
        let (lock, _) = make(fingers: [.stopped])
        await lock.listen()
        #expect(lock.locked && lock.reader == nil)
        lock.macWoke()
        #expect(lock.wakes == 1)
    }

    @Test func aLockoutAsksForThePassword() async {
        let (lock, _) = make(fingers: [.lockedOut])
        await lock.listen()
        #expect(lock.locked)
        #expect(lock.problem == .touchIDOff)
        lock.password = "sam"
        await lock.submit()
        #expect(!lock.locked)
    }

    @Test func aWrongPasswordClearsAndNudgesTheField() async {
        let (lock, _) = make()
        lock.password = "nope"
        await lock.submit()
        #expect(lock.locked)
        #expect(lock.password.isEmpty)
        #expect(lock.wrongPasswords == 1)
        #expect(lock.problem == .wrongPassword)
        lock.password = "s"
        #expect(lock.problem == nil)
    }

    @Test func comingBackLocksOnlyAfterLongAwayWhenAsked() async {
        let (lock, _) = make()
        lock.password = "sam"
        await lock.submit()
        lock.appLeft()
        lock.appReturned()
        #expect(!lock.locked)
        lock.when = .alsoAway
        lock.appLeft()
        lock.appReturned()
        #expect(!lock.locked)  // back at once
    }

    @Test func noSensorMeansPasswordOnly() async {
        let (lock, auth) = make()
        auth.sensor = false
        await lock.listen()
        #expect(!lock.hasSensor)
        #expect(auth.reads == 0)
    }

    @Test func touchIDOffInSettingsMeansPasswordOnly() async {
        let (lock, auth) = make()
        scratch.defaults.set(false, forKey: Prefs.useTouchID.key)
        await lock.listen()
        #expect(!lock.hasSensor)
        #expect(auth.reads == 0)
    }
}

/// A sensor that answers from a script, and one password.
@MainActor
final class FakeAuth: Authenticator {
    var fingers: [FingerResult]
    let password: String
    var sensor = true
    private(set) var reads = 0

    init(fingers: [FingerResult] = [], password: String = "sam") {
        self.fingers = fingers
        self.password = password
    }

    func hasSensor() -> Bool { sensor }
    func readFinger(_ context: LAContext) async -> FingerResult {
        reads += 1
        return fingers.isEmpty ? .stopped : fingers.removeFirst()
    }
    func checkPassword(_ password: String) async -> Bool { password == self.password }
}
