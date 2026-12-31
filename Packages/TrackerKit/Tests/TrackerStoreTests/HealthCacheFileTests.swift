import Foundation
import Testing
import TrackerDomain
@testable import TrackerStore

@Suite struct HealthCacheFileTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "health-" + UUID().uuidString)

    @Test func snapshotSurvivesARoundTripOutsideBackups() async throws {
        let cache = HealthCacheFile(directory: directory)
        defer { try? cache.remove() }
        #expect(try cache.load() == nil)
        let snapshot = HealthSnapshot(basis: .init(zoneID: "Europe/Kyiv", metrics: [.steps, .restingEnergy]))
        try cache.save(snapshot)
        #expect(try cache.load() == snapshot)
        #expect(try ProtectedDirectory.isExcludedFromBackup(directory))
        try cache.remove()
        #expect(try cache.load() == nil)
    }

    @Test func anUnreadableFileIsReplacedInsteadOfBlocking() throws {
        let cache = HealthCacheFile(directory: directory)
        defer { try? cache.remove() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"future\":1}".utf8).write(to: directory.appending(path: "snapshot.json"))
        #expect(try cache.load() == nil)
    }
}
