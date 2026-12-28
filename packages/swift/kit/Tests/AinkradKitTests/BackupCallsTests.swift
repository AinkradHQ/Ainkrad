import Foundation
import Testing

@testable import AinkradKit

/// Core's backups: the list with the last run, and Back Up Now.
struct BackupCallsTests {
    @Test func theListCarriesTheLastFailureAndBackUpNowAnswersTheBackup() async throws {
        let list = """
            {"folder":"/srv/ainkrad/backups","keep":7,"manual_keep":3,"hour":3,
            "backups":[{"name":"core-2026-12-20-030000-000Z.dump","size":482133,"created_at":"2026-12-20T03:00:01Z"}],
            "last":{"at":"2026-12-20T14:00:00Z","ok":false,"error":"pg_dump failed (exit status: 1): no space left."}}
            """
        let made = #"{"name":"manual-2026-12-20-141502-120Z.dump","size":482140,"created_at":"2026-12-20T14:15:03Z"}"#
        let core = try connection(ScriptedTransport([.json(200, list), .json(201, made)]))
        let backups = try await core.coreBackups()
        #expect(backups.keep == 7 && backups.folder == "/srv/ainkrad/backups")
        #expect(backups.backups.first?.size == 482133)
        #expect(backups.last?.ok == false && backups.last?.error == "pg_dump failed (exit status: 1): no space left.")
        #expect(try await core.backUpCore().name == "manual-2026-12-20-141502-120Z.dump")
        #expect(backups.manualKeep == 3)
    }
}
