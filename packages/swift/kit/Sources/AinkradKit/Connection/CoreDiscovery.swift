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

    /// The Cores that are announced and answer, each time that list changes, until the task is cancelled. Sorted by name.
    /// An announcement outlives a Core that stopped without saying goodbye (a crash, a cut network), so each one is
    /// checked, and checked again every `recheck`.
    public static func browse(recheck: Duration = .seconds(2)) -> AsyncStream<[NearbyCore]> {
        AsyncStream { continuation in
            let task = Task {
                let announced = Announced()
                let browsing = Task { for await cores in announcements() { await announced.set(cores) } }
                defer { browsing.cancel() }
                var last: [NearbyCore]?
                while !Task.isCancelled {
                    let alive = await answering(await announced.cores)
                    if alive != last {
                        continuation.yield(alive)
                        last = alive
                    }
                    try? await Task.sleep(for: last?.isEmpty == false ? recheck : .milliseconds(500))
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    /// The Cores whose health check answers within a moment, sorted by name.
    static func answering(_ cores: [NearbyCore]) async -> [NearbyCore] {
        await withTaskGroup(of: NearbyCore?.self) { group in
            for core in cores {
                group.addTask {
                    var request = URLRequest(url: core.endpoint.apiURL.appending(path: "health"), timeoutInterval: 1.5)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    let response = try? await URLSession.shared.data(for: request).1 as? HTTPURLResponse
                    return response?.statusCode == 200 ? core : nil
                }
            }
            var alive: [NearbyCore] = []
            for await core in group { if let core { alive.append(core) } }
            return alive.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// What Bonjour announces, each time it changes.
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
    func set(_ cores: [NearbyCore]) { self.cores = cores }
}
