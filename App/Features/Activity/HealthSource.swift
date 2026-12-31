import Foundation
import TrackerAdapters
import TrackerDomain
import TrackerStore

/// What stands behind the numbers: Apple Health with an encrypted cache, or made-up samples in tests.
struct HealthSource {
    let reader: any HealthReading
    let cache: any HealthCache
    /// Holds what the person agreed to read, and no data.
    let choices: UserDefaults
    /// Removes the cache for good.
    let erase: @Sendable () async throws -> Void

    static func current(usesFakeServices: Bool) -> HealthSource {
        #if DEBUG
        if usesFakeServices { return ActivityDemo.source() }
        #endif
        let cache = HealthFile(HealthCacheFile(
            directory: URL.applicationSupportDirectory.appending(path: "Health", directoryHint: .isDirectory)
        ))
        return HealthSource(reader: HealthKitReader(), cache: cache, choices: .standard) { try await cache.erase() }
    }
}

/// The cache file until it is erased. After that a read that is still running can no longer bring the numbers back.
private actor HealthFile: HealthCache {
    private let file: HealthCacheFile
    private var isErased = false

    init(_ file: HealthCacheFile) { self.file = file }

    func load() throws -> HealthSnapshot? { isErased ? nil : try file.load() }

    func save(_ snapshot: HealthSnapshot) throws {
        if !isErased { try file.save(snapshot) }
    }

    func erase() throws {
        isErased = true
        try file.remove()
    }
}
