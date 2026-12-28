import AinkradKit
import Foundation

/// Why Connect didn't work, in words the person can act on.
struct SetupProblem: Equatable, Sendable {
    /// How long a pairing or join code works, as Core sets it (`pairing.rs`).
    static let codeLifetime = "10 minutes"

    let title: String
    let text: String
    /// A warning (amber) rather than an error (red): nothing is wrong with what they typed.
    var warning = false

    init(title: String, text: String, warning: Bool = false) {
        self.title = title
        self.text = text
        self.warning = warning
    }

    init(_ error: any Error, endpoint: CoreEndpoint? = nil) {
        switch error {
        case PairingLink.Invalid.notALink:
            self.init(
                title: "That isn't a pairing link.", text: "It starts with ainkrad://pair. Copy it again from the Core."
            )
        case PairingLink.Invalid.endpoint(let invalid): self.init(invalid)
        case let invalid as CoreEndpoint.Invalid: self.init(invalid)
        case CoreError.invalid:
            self.init(
                title: "That code didn't work.",
                text:
                    "A code works once, for \(SetupProblem.codeLifetime). On the server, run sudo ainkrad core pair for a new one."
            )
        case CoreError.unreachable:
            self.init(
                title: "Can't reach \(endpoint?.display ?? "the Core").",
                text: "Check the address, and that the Core is running and this Mac can reach it.")
        case CoreError.incompatible(let api) where api > CoreConnection.supportedAPI:
            self.init(
                title: "This app is too old for the Core.", text: "Update Ainkrad, then connect again.", warning: true)
        case CoreError.incompatible:
            self.init(
                title: "This Core is too old for the app.",
                text: "Update it on the Core, then connect again.", warning: true)
        case CoreError.rateLimited:
            self.init(title: "Too many tries.", text: "Wait a minute, then try again.", warning: true)
        default:
            self.init(title: "That didn't work.", text: "Something unexpected went wrong. Try again.")
        }
    }

    private init(_ invalid: CoreEndpoint.Invalid) {
        switch invalid {
        case .insecure:
            self.init(title: "Use an https address.", text: "Plain http only works for a Core on this Mac.")
        case .notAURL, .unsupportedScheme:
            self.init(
                title: "That isn't a Core address.", text: "It looks like core.example.com or core.example.com:7420.")
        }
    }
}
