import Foundation

/// Core's database backups (contracts `/core/backups`): names, sizes and times on the Core box, and how the last run
/// went. Never a backup's contents.
public typealias CoreBackup = Components.Schemas.CoreBackup
public typealias CoreBackups = Components.Schemas.CoreBackups
public typealias BackupRun = Components.Schemas.BackupRun

extension CoreConnection {
    /// The backups, newest first, where they are kept, and the last run.
    public func coreBackups() async throws(CoreError) -> CoreBackups {
        try await call { try await $0.listCoreBackups().ok.body.json }
    }

    /// One backup now; answers once Core has written it. A failure's reason is the last run in ``coreBackups()``.
    @discardableResult
    public func backUpCore() async throws(CoreError) -> CoreBackup {
        try await call { try await $0.createCoreBackup().created.body.json }
    }
}
