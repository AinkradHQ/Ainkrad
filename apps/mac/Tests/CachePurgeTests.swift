import Foundation
import Testing

@testable import AinkradMac

/// Older builds left Core's answers (the device token, note bodies) in the URL cache on disk: launch removes them.
struct CachePurgeTests {
    /// L-1: the cache files an older build left go; anything else in the folder stays.
    @Test func theLeftoverURLCacheIsPurged() throws {
        let scratch = Scratch()
        try FileManager.default.createDirectory(at: scratch.folder, withIntermediateDirectories: true)
        for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "keep.txt"] {
            try Data("x".utf8).write(to: scratch.folder.appending(path: name))
        }
        try FileManager.default.createDirectory(
            at: scratch.folder.appending(path: "fsCachedData"), withIntermediateDirectories: true)
        CachePurge.purge(scratch.folder)
        let left = try FileManager.default.contentsOfDirectory(atPath: scratch.folder.path)
        #expect(left == ["keep.txt"])
    }
}
