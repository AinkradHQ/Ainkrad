import Foundation

/// Ainkrad updating itself (contracts `/updates`, `/runners/{id}/update`): Core's version, the newest signed release,
/// how Core's own update went, and machines following Core to its version.
public typealias Updates = Components.Schemas.Updates
public typealias Release = Components.Schemas.Release
public typealias UpdateRun = Components.Schemas.UpdateRun
public typealias MachineUpdate = Components.Schemas.MachineUpdate

extension CoreConnection {
    /// Core's version, the newest release when it is newer, and Core's last update.
    public func updates() async throws(CoreError) -> Updates {
        try await call { try await $0.getUpdates().ok.body.json }
    }

    /// Looks for a new release now; a look that fails comes back in `checkError`.
    public func checkUpdates() async throws(CoreError) -> Updates {
        try await call { try await $0.checkUpdates().ok.body.json }
    }

    /// Asks Core's server to install the newer release. Core restarts on the way.
    public func installUpdate() async throws(CoreError) -> Updates {
        try await call { try await $0.installUpdate().accepted.body.json }
    }

    /// Turns automatic updates on or off.
    public func setAutomaticUpdates(_ on: Bool) async throws(CoreError) -> Updates {
        try await call { try await $0.updateUpdates(body: .json(.init(auto: on))).ok.body.json }
    }

    /// Asks a machine to update to Core's version; with `now`, without waiting for its AI Sessions.
    public func upgradeRunner(id: String, now: Bool) async throws(CoreError) -> Runner {
        try await call {
            try await $0.upgradeRunner(path: .init(id: id), body: .json(.init(now: now))).accepted.body.json
        }
    }
}
