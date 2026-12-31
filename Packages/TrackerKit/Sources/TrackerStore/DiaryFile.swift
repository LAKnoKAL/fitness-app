import CoreData
import Foundation
import SQLite3
import SwiftData

/// The diary as files on the phone. SwiftData neither says which version wrote them nor whether they are damaged, and it
/// leaves copies of removed words in them.
struct DiaryFile {
    let directory: URL
    var store: URL { directory.appending(path: "diary.store", directoryHint: .notDirectory) }

    /// The store and what SQLite keeps next to it. The newest changes may be in the second file only.
    private static let names = ["diary.store", "diary.store-wal", "diary.store-shm"]

    private static func files(in folder: URL) -> [URL] {
        names.map { folder.appending(path: $0, directoryHint: .notDirectory) }
            .filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    func protect(_ protection: ProtectedDirectory.Protection) throws {
        for file in Self.files(in: directory) { try ProtectedDirectory.protect(file, protection) }
    }

    // MARK: Version

    /// An older app would open the file of a newer one without a word and drop every column it does not know.
    func refuseNewerVersion(than known: Schema.Version) throws {
        // Nothing to compare in a new diary, and what is wrong with an unreadable file shows when it is opened.
        guard let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(type: .sqlite, at: store),
              let versions = metadata[NSStoreModelVersionIdentifiersKey] as? [String] else { return }
        let newest = [known.major, known.minor, known.patch]
        if versions.contains(where: { newest.lexicographicallyPrecedes($0.split(separator: ".").compactMap { Int($0) }) }) {
            throw DatabaseError.newerVersion
        }
    }

    // MARK: What only SQLite knows

    /// A file that cannot be read now, because the phone is locked or full, is not damaged.
    var isDamaged: Bool {
        withConnection { connection in
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            var code = sqlite3_prepare_v2(connection, "PRAGMA quick_check(1)", -1, &statement, nil)
            if code == SQLITE_OK { code = sqlite3_step(statement) }
            if code == SQLITE_ROW { return sqlite3_column_text(statement, 0).map { String(cString: $0) } != "ok" }
            return code & 0xFF == SQLITE_CORRUPT || code & 0xFF == SQLITE_NOTADB
        } ?? false
    }

    /// Gives back the space of removed rows and empties the list of recent changes. Both hold copies of what was removed.
    func wipeRemovedRows() {
        withConnection { sqlite3_exec($0, "PRAGMA incremental_vacuum; PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) }
    }

    @discardableResult
    private func withConnection<Result>(_ body: (OpaquePointer?) -> Result) -> Result? {
        var connection: OpaquePointer?
        defer { sqlite3_close_v2(connection) }
        let path = store.path(percentEncoded: false)
        guard sqlite3_open_v2(path, &connection, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(connection, 1000)
        return body(connection)
    }

    // MARK: Setting aside

    private var damagedFolder: URL { directory.appending(path: "Damaged", directoryHint: .isDirectory) }

    /// Moves the files into a folder named after the moment. Nothing in them changes.
    func setAside(at moment: Date) throws {
        let name = moment.formatted(.iso8601.timeSeparator(.omitted))
        let folder = damagedFolder.appending(path: name, directoryHint: .isDirectory)
        try ProtectedDirectory.prepare(folder, protection: .complete)
        for file in Self.files(in: directory) {
            let target = folder.appending(path: file.lastPathComponent, directoryHint: .notDirectory)
            try FileManager.default.moveItem(at: file, to: target)
            try ProtectedDirectory.protect(target, .complete)
        }
    }

    var filesInUse: [URL] { Self.filesWithContent(in: directory) }

    /// Newest first.
    var filesSetAside: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: damagedFolder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent > $1.lastPathComponent }.flatMap(Self.filesWithContent)
    }

    func removeFilesSetAside() throws { try ProtectedDirectory.remove(damagedFolder) }

    /// The third file only helps SQLite to find its way in the second one.
    private static func filesWithContent(in folder: URL) -> [URL] {
        files(in: folder).filter { $0.lastPathComponent != names[2] }
            .filter { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 > 0 }
    }
}
