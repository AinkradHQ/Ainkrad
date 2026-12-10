import AinkradKit
import Foundation
import Observation

/// This Mac's Core: its address (in the defaults), its device token (in the Keychain) and the live connection. It keeps
/// the top bar's Core icon (`ShellModel.link`) and the Core menu's rows up to date. Every feature talks to Core through
/// `connection`.
@MainActor @Observable
final class CoreAccount {
    static let endpointKey = "coreEndpoint"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let tokens: any TokenStore
    @ObservationIgnored private let shell: ShellModel
    /// The connection, once this Mac is paired; nil until then.
    private(set) var connection: CoreConnection?
    /// A debug screenshot launch: no Keychain, no Core.
    @ObservationIgnored private var previewing = false
    /// The launch's reconnect has run: until then nobody knows whether Setup is needed.
    private(set) var restored = false

    init(shell: ShellModel, defaults: UserDefaults = .standard, tokens: any TokenStore = KeychainTokenStore()) {
        self.shell = shell
        self.defaults = defaults
        self.tokens = tokens
    }

    /// The Core this Mac was paired with, if it was.
    private var savedEndpoint: CoreEndpoint? {
        defaults.string(forKey: Self.endpointKey).flatMap { try? CoreEndpoint($0) }
    }

    /// At launch: reconnects to the saved Core. A revoked token forgets the pairing, so Setup shows again; an
    /// unreachable Core keeps it (the icon says "Reconnecting…").
    func restore() async {
        defer { restored = true }
        guard !previewing, let endpoint = savedEndpoint else { return }
        let tokens = self.tokens
        // The Keychain can stall (an item an earlier build wrote makes macOS check access): never on the main thread.
        guard let token = await Task.detached(operation: { try? tokens.token(for: endpoint) }).value else { return }
        let connection = CoreConnection(endpoint: endpoint, token: token)
        self.connection = connection
        shell.coreAddress = endpoint.display
        do {
            show(try await connection.connect())
        } catch .unauthenticated {
            forget(endpoint)
        } catch .incompatible {
            shell.link = .updateCore
        } catch {
            shell.link = .reconnecting
        }
    }

    /// Pairs with the Core at `endpoint` using a one-time `code`, then keeps the token and the address.
    func pair(_ endpoint: CoreEndpoint, code: String) async throws(CoreError) {
        let paired = try await CoreConnection.pair(
            at: endpoint, code: code, name: Self.deviceName, platform: Self.platform)
        do {
            let tokens = self.tokens
            try await Task.detached { try tokens.save(paired.token, for: endpoint) }.value
        } catch {
            // ponytail: the claimed device stays on Core unused; Machines → Apps can remove it once that screen exists.
            throw .unexpected(status: nil)
        }
        defaults.set(endpoint.url.absoluteString, forKey: Self.endpointKey)
        connection = CoreConnection(endpoint: endpoint, token: paired.token)
        shell.coreAddress = endpoint.display
        show(paired.core)
    }

    private func show(_ core: Components.Schemas.Health) {
        shell.link = .connected
        shell.coreName = core.name
        shell.coreVersion = core.version
    }

    private func forget(_ endpoint: CoreEndpoint) {
        let tokens = self.tokens
        Task.detached { try? tokens.removeToken(for: endpoint) }
        defaults.removeObject(forKey: Self.endpointKey)
        connection = nil
        shell.link = .notConnected
        shell.coreAddress = nil
        shell.coreName = nil
        shell.coreVersion = nil
    }

    /// The name Core lists this Mac under: the one in System Settings → General → About.
    private static var deviceName: String { Host.current().localizedName ?? "Mac" }

    private static var platform: String {
        #if arch(arm64)
        "macos-arm64"
        #else
        "macos-x86_64"
        #endif
    }
}

#if DEBUG
extension CoreAccount {
    /// For `-shellPreview`: paired (a connection that is never used) or not, without touching the Keychain.
    func preview(paired: Bool) {
        previewing = true
        if paired, let endpoint = try? CoreEndpoint("https://home-core.local:7420") {
            connection = CoreConnection(endpoint: endpoint, token: "preview")
        }
    }
}
#endif

extension CoreEndpoint {
    /// The address as people write it: host and port, without the scheme.
    var display: String {
        guard let host = url.host() else { return url.absoluteString }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// An address as typed in Setup, where the scheme is usually left out: https, or http for a Core on this Mac (as
    /// `ak dev` runs it).
    init(typed text: String) throws(Invalid) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("://") else {
            try self.init(trimmed)
            return
        }
        let host = trimmed.split(separator: ":").first.map { $0.lowercased() } ?? ""
        let local = ["localhost", "127.0.0.1"].contains(host) || trimmed.hasPrefix("[::1]")
        try self.init((local ? "http://" : "https://") + trimmed)
    }
}
