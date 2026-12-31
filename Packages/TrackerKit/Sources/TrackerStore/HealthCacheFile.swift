import Foundation
import TrackerDomain

/// Imported Health totals in one encrypted file outside backups. It can be read only while the phone is unlocked.
public struct HealthCacheFile: HealthCache {
    private let directory: URL
    private var file: URL { directory.appending(path: "snapshot.json") }

    public init(directory: URL) { self.directory = directory }

    public func load() throws -> HealthSnapshot? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        // Written by another version. Reading Health again replaces it.
        return try? JSONDecoder().decode(HealthSnapshot.self, from: data)
    }

    public func save(_ snapshot: HealthSnapshot) throws {
        try ProtectedDirectory.prepare(directory, protection: .complete)
        try ProtectedDirectory.write(try JSONEncoder().encode(snapshot), to: file, protection: .complete)
    }

    public func remove() throws { try ProtectedDirectory.remove(directory) }
}
