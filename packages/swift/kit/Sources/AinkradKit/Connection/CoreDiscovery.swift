import Foundation
import Network

/// A Core announcing itself on this network (Bonjour `_ainkrad._tcp`, see Core's `discovery.rs`).
public struct NearbyCore: Hashable, Sendable, Identifiable {
    /// The name its owner gave it.
    public let name: String
    /// Where to reach it: the address in its announcement, checked like any other.
    public let endpoint: CoreEndpoint
    public var id: CoreEndpoint { endpoint }

    public init(name: String, endpoint: CoreEndpoint) {
        self.name = name
        self.endpoint = endpoint
    }

    /// The Core a browse result describes, when its TXT record has a usable `url`.
    init?(name: String, txt: [String: String]) {
        guard let url = txt["url"], let endpoint = try? CoreEndpoint(url) else { return nil }
        self.name = name
        self.endpoint = endpoint
    }
}

/// Cores on this network, as they come and go. The first browse makes macOS ask for Local Network access; the app needs
/// `NSBonjourServices` (`_ainkrad._tcp`) and `NSLocalNetworkUsageDescription` in its Info.plist.
public enum CoreDiscovery {
    public static let serviceType = "_ainkrad._tcp"

    /// Asks a Core its name (`GET /api/health`); nil when it doesn't answer in a moment.
    public typealias Probe = @Sendable (CoreEndpoint) async -> String?

    /// The Cores that are announced and answer to their name, each time that list changes, until the task is cancelled
    /// or browsing stops (Local Network access turned off). Sorted by name. An announcement outlives a Core that stopped
    /// without saying goodbye (a crash, a cut network), so each one is checked, and checked again every `recheck`.
    public static func browse(recheck: Duration = .seconds(2), probe: @escaping Probe = health) -> AsyncStream<
        [NearbyCore]
    > {
        AsyncStream { continuation in
            let task = Task {
                let announced = Announced()
                let browsing = Task {
                    for await cores in announcements() { await announced.set(cores) }
                    await announced.end()
                }
                defer { browsing.cancel() }
                var last: [NearbyCore]?
                while !Task.isCancelled, await !announced.ended {
                    let alive = await answering(await announced.cores, probe: probe)
                    if alive != last {
                        continuation.yield(alive)
                        last = alive
                    }
                    // Quick while nothing is listed yet, so a Core shows as soon as it is found.
                    try? await Task.sleep(for: last?.isEmpty == false ? recheck : .milliseconds(500))
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    /// The Cores that answer with the name they announce, sorted by name. The name check matters for a Core announced
    /// at a loopback address: on another computer that address is that computer itself.
    static func answering(_ cores: [NearbyCore], probe: @escaping Probe) async -> [NearbyCore] {
        await withTaskGroup(of: NearbyCore?.self) { group in
            for core in cores {
                group.addTask { await probe(core.endpoint) == core.name ? core : nil }
            }
            var alive: [NearbyCore] = []
            for await core in group { if let core { alive.append(core) } }
            return alive.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// The real probe: an unauthenticated health check with a short timeout.
    @Sendable public static func health(_ endpoint: CoreEndpoint) async -> String? {
        var request = URLRequest(url: endpoint.apiURL.appending(path: "health"), timeoutInterval: 1.5)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        struct Health: Decodable { let name: String }
        return try? JSONDecoder().decode(Health.self, from: data).name
    }

    /// What Bonjour announces, each time it changes; it ends when browsing fails.
    static func announcements() -> AsyncStream<[NearbyCore]> {
        AsyncStream { continuation in
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: .tcp)
            browser.browseResultsChangedHandler = { @Sendable results, _ in
                let cores = results.compactMap { result -> NearbyCore? in
                    guard case .service(let name, _, _, _) = result.endpoint,
                        case .bonjour(let record) = result.metadata
                    else { return nil }
                    return NearbyCore(name: name, txt: record.dictionary)
                }
                continuation.yield(Array(Set(cores)))
            }
            browser.stateUpdateHandler = { @Sendable state in
                if case .failed = state { continuation.finish() }
            }
            continuation.onTermination = { @Sendable _ in browser.cancel() }
            browser.start(queue: DispatchQueue(label: "io.ainkrad.discovery"))
        }
    }
}

/// The latest announcements, shared between the browse and the checks.
private actor Announced {
    private(set) var cores: [NearbyCore] = []
    private(set) var ended = false
    func set(_ cores: [NearbyCore]) { self.cores = cores }
    func end() { ended = true }
}
