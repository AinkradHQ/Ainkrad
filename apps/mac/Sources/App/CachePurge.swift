import Foundation

/// Older builds let `URLSession`'s default disk cache keep Core's answers in `Caches/<bundle>/Cache.db`, in plain
/// text: the pairing answer with the device token, every note body and version (audit L-1). Core requests now skip
/// every cache (`URLSession.core`); at launch, what is left on disk goes, and the shared cache (wallpaper photos)
/// stays in memory.
enum CachePurge {
    /// `URLCache`'s files: the database, its journal and the folder of large bodies.
    static let files = ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"]

    /// Runs before anything makes a request, so no cache is open yet.
    static func atLaunch() {
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
            let bundle = Bundle.main.bundleIdentifier
        {
            purge(caches.appending(path: bundle, directoryHint: .isDirectory))
        }
        URLCache.shared = URLCache(memoryCapacity: 16 << 20, diskCapacity: 0)
    }

    /// Removes the cache files in `folder`; anything else there stays.
    static func purge(_ folder: URL) {
        for name in files { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    }
}
