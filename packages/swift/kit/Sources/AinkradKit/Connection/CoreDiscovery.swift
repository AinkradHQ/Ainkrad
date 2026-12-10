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

    /// The Cores found so far, each time the list changes, until the task is cancelled. Sorted by name.
    public static func browse() -> AsyncStream<[NearbyCore]> {
        AsyncStream { continuation in
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: .tcp)
            browser.browseResultsChangedHandler = { @Sendable results, _ in
                let cores = results.compactMap { result -> NearbyCore? in
                    guard case .service(let name, _, _, _) = result.endpoint,
                        case .bonjour(let record) = result.metadata
                    else { return nil }
                    return NearbyCore(name: name, txt: record.dictionary)
                }
                continuation.yield(
                    Array(Set(cores)).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
            }
            browser.stateUpdateHandler = { @Sendable state in
                if case .failed = state { continuation.finish() }
            }
            continuation.onTermination = { @Sendable _ in browser.cancel() }
            browser.start(queue: DispatchQueue(label: "io.ainkrad.discovery"))
        }
    }
}
