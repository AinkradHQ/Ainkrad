import AinkradKit
import Foundation
import Observation
import OpenAPIRuntime
import OpenAPIURLSession

/// This Mac's Core: its address (in the defaults), its device token (in the Keychain) and the live connection. It keeps
/// the top bar's Core icon (`ShellModel.link`) and the Core menu's rows up to date. Every feature talks to Core through
/// `connection`.
@MainActor @Observable
final class CoreAccount {
    static let endpointKey = "coreEndpoint"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let tokens: any TokenStore
    @ObservationIgnored private let shell: ShellModel
    /// How requests reach Core: `URLSession`, or a scripted Core in tests.
    @ObservationIgnored private let transport: any ClientTransport
    /// The connection, once this Mac is paired; nil until then.
    private(set) var connection: CoreConnection?
    /// This Mac's id among Core's devices, once Core has said it.
    @ObservationIgnored private var deviceID: String?
    /// The pairing was forgotten, by whatever way (Settings, a revoked token, Core removing this Mac): Setup starts over.
    @ObservationIgnored var onSignedOut: (@MainActor () -> Void)?
    /// Core's sessions, projects and machines, kept live while there is a connection (`follow()`).
    let stores = CoreStores()
    /// Changes whenever the connection does: a view's `.task(id:)` follows the new one.
    var connectionID: ObjectIdentifier? { connection.map(ObjectIdentifier.init) }
    /// A debug screenshot launch: no Keychain, no Core.
    @ObservationIgnored private var previewing = false
    /// The launch's reconnect has run: until then nobody knows whether Setup is needed.
    private(set) var restored = false

    init(
        shell: ShellModel, defaults: UserDefaults = .standard, tokens: any TokenStore = KeychainTokenStore(),
        transport: any ClientTransport = URLSessionTransport.core
    ) {
        self.shell = shell
        self.defaults = defaults
        self.tokens = tokens
        self.transport = transport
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
        let connection = CoreConnection(endpoint: endpoint, token: token, transport: transport)
        self.connection = connection
        shell.coreAddress = endpoint.display
        await read(connection)
    }

    /// The live link dropped or came back: the top bar says so, and on its return what Core says about itself is read
    /// again (an update it ran changes its version; a launch while it was down never heard it).
    func linked(_ up: Bool) async {
        guard let connection else { return }
        if up { await read(connection) } else { shell.link = .reconnecting }
    }

    /// Reads what Core says about itself and this device into the top bar.
    private func read(_ connection: CoreConnection) async {
        do {
            let core = try await connection.connect()
            // Health needs no token: `/me` is what tells a revoked one.
            deviceID = try await connection.call { try await $0.getMe().ok.body.json }.device.id
            show(core)
        } catch .unauthenticated {
            await forget(connection.endpoint)
        } catch .incompatible {
            shell.link = .updateCore
        } catch {
            shell.link = .reconnecting
        }
    }

    /// Pairs with the Core at `endpoint` using a one-time `code`, then keeps the token and the address.
    func pair(_ endpoint: CoreEndpoint, code: String) async throws(CoreError) {
        let paired = try await CoreConnection.pair(
            at: endpoint, code: code, name: Self.deviceName, platform: Self.platform, transport: transport)
        do {
            let tokens = self.tokens
            try await Task.detached { try tokens.save(paired.token, for: endpoint) }.value
        } catch {
            // ponytail: the claimed device stays on Core unused; Machines → Apps can remove it once that screen exists.
            throw .unexpected(status: nil)
        }
        defaults.set(endpoint.url.absoluteString, forKey: Self.endpointKey)
        connection = CoreConnection(endpoint: endpoint, token: paired.token, transport: transport)
        deviceID = paired.deviceID
        shell.coreAddress = endpoint.display
        show(paired.core)
    }

    /// Keeps `stores` following Core until the task is cancelled; run it again when `connection` changes. A revoked
    /// token forgets the pairing, so Setup shows again.
    func follow() async {
        guard let connection, !previewing, let endpoint = savedEndpoint else { return }
        do {
            try await stores.follow(connection)
        } catch .unauthenticated {
            await forget(endpoint)
        } catch {
            // `follow` throws nothing else: every other failure is retried inside it.
        }
    }

    private func show(_ core: Components.Schemas.Health) {
        AppLog.note("core connected: \(core.name) \(core.version)")
        shell.link = .connected
        shell.coreName = core.name
        shell.coreVersion = core.version
    }

    /// Leaves this Core from Settings: Disconnect this Mac… revokes the token on Core first (`DELETE /me`, so it can't be
    /// used again), Forget This Core… only signs out here. Either way the pairing is forgotten, so Setup shows again;
    /// nothing on Core is deleted.
    func signOut(revoke: Bool) async throws(CoreError) {
        guard let endpoint = savedEndpoint else { return }
        if revoke, let connection {
            do {
                _ = try await connection.call { try await $0.leave().noContent }
            } catch .unauthenticated {
                // Already revoked: nothing left to do on Core.
            }
        }
        await forget(endpoint)
    }

    /// What `ainkrad` needs to act as this Mac (`apps/cli/src/connection.rs`): the Core's address and name, this Mac's
    /// device id and its token. Only for a CLI the app starts itself, written to a 0600 file it removes afterwards.
    func cliConnection(deviceID: String) async -> CLIConnection? {
        guard let endpoint = savedEndpoint else { return nil }
        let tokens = self.tokens
        guard let token = await Task.detached(operation: { try? tokens.token(for: endpoint) }).value else { return nil }
        return CLIConnection(
            coreURL: endpoint.url.absoluteString, coreName: shell.coreName ?? endpoint.shortName, deviceID: deviceID,
            token: token)
    }

    /// Core removed this Mac (Machines → Apps, or `ainkrad device remove`): forget the pairing now, rather than at the
    /// next reconnect.
    func heard(_ event: Event) {
        guard event.kind == "device.revoked", event.subject == deviceID, let endpoint = savedEndpoint else { return }
        Task { await forget(endpoint) }
    }

    /// The token was revoked: forget the pairing, so Setup shows again. The Keychain delete is awaited, so a pairing
    /// that follows at once can't have its new token removed by it.
    private func forget(_ endpoint: CoreEndpoint) async {
        let tokens = self.tokens
        await Task.detached { try? tokens.removeToken(for: endpoint) }.value
        AppLog.note("signed out of the core")
        defaults.removeObject(forKey: Self.endpointKey)
        connection = nil
        deviceID = nil
        shell.link = .notConnected
        shell.coreAddress = nil
        shell.coreName = nil
        shell.coreVersion = nil
        onSignedOut?()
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

/// The CLI's saved connection, in the shape `apps/cli/src/connection.rs` reads.
struct CLIConnection: Encodable, Sendable {
    let coreURL: String
    let coreName: String
    let deviceID: String
    let token: String

    enum CodingKeys: String, CodingKey {
        case coreURL = "core_url"
        case coreName = "core_name"
        case deviceID = "device_id"
        case token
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
