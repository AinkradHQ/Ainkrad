import Foundation
import LocalAuthentication
import OpenDirectory

/// Who may open Ainkrad: this Mac's owner, by Touch ID or the Mac password. Both are checked on this Mac; Core is never
/// involved. A protocol so tests can stand in for the sensor and the password.
@MainActor
protocol Authenticator {
    /// This Mac can read a finger now (a sensor, with fingers enrolled, the lid open).
    func hasSensor() -> Bool
    /// Waits for a finger on the sensor, read into `context` (shown by its `LAAuthenticationView`).
    func readFinger(_ context: LAContext) async -> FingerResult
    /// The Mac account's password is `password`.
    func checkPassword(_ password: String) async -> Bool
}

enum FingerResult: Equatable, Sendable {
    case accepted
    /// Not this Mac's owner's finger: keep listening.
    case refused
    /// Too many misses: macOS wants the password before Touch ID works again.
    case lockedOut
    /// macOS ended the read itself (the Mac slept, its screen locked, another Touch ID prompt took the sensor): read
    /// again.
    case interrupted
    /// Stopped without an answer: the app went to the background, or the lock moved on.
    case stopped
}

/// The real one: LocalAuthentication for the finger, OpenDirectory for the password.
struct MacAuthenticator: Authenticator {
    func hasSensor() -> Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    func readFinger(_ context: LAContext) async -> FingerResult {
        await withCheckedContinuation { done in
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "open Ainkrad") {
                ok, error in
                done.resume(returning: ok ? .accepted : Self.result(of: error))
            }
        }
    }

    private nonisolated static func result(of error: (any Error)?) -> FingerResult {
        switch (error as? LAError)?.code {
        case .authenticationFailed: .refused
        case .biometryLockout: .lockedOut
        case .systemCancel, .notInteractive, .biometryNotAvailable: .interrupted
        default: .stopped
        }
    }

    func checkPassword(_ password: String) async -> Bool {
        await Task.detached { Self.verify(password) }.value
    }

    /// The local account's own check, as the login window makes it; it can take a moment, so never on the main thread.
    private nonisolated static func verify(_ password: String) -> Bool {
        do {
            let node = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes))
            let record = try node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
            try record.verifyPassword(password)
            return true
        } catch {
            return false
        }
    }
}
