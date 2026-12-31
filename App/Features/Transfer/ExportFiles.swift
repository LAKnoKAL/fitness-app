import Foundation
import TrackerDomain
import TrackerStore

nonisolated struct ExportFile: Sendable {
    let name: String
    let data: Data
}

/// Folder for files on their way out. They are encrypted while the phone is locked, stay out of backups and are
/// deleted as soon as the share sheet closes.
nonisolated enum ExportFolder {
    private static var root: URL { .temporaryDirectory.appending(path: "Exports", directoryHint: .isDirectory) }

    static func write(_ files: [ExportFile]) throws -> [URL] {
        try clear()
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try ProtectedDirectory.prepare(root, protection: .complete)
        try ProtectedDirectory.prepare(folder, protection: .complete)
        return try files.map { file in
            let url = folder.appending(path: file.name, directoryHint: .notDirectory)
            try ProtectedDirectory.write(file.data, to: url, protection: .complete)
            return url
        }
    }

    static func clear() throws { try ProtectedDirectory.remove(root) }
}

/// Clears what an interrupted share left behind, and forgets the last export together with the diary.
final class ExportService: DiaryService {
    func start(in app: AppModel) async { try? ExportFolder.clear() }

    func erase() async throws {
        try ExportFolder.clear()
        ExportLog.forget()
    }
}

/// When the whole diary was last handed over as an archive. The note belongs to one diary: after erasing or starting
/// again there is no copy of what is on the phone now. Nothing about the content is stored.
nonisolated enum ExportLog {
    struct Entry: Equatable, Sendable {
        let date: Date
        let isWhole: Bool
    }

    private static let key = "lastArchive"

    static func last(for diary: UUID?) -> Entry? {
        guard let diary, let stored = UserDefaults.standard.dictionary(forKey: key), stored["diary"] as? String == diary.uuidString,
              let date = stored["date"] as? Date else { return nil }
        return Entry(date: date, isWhole: stored["whole"] as? Bool ?? false)
    }

    static func save(_ entry: Entry, for diary: UUID?) {
        guard let diary else { return }
        UserDefaults.standard.set(["diary": diary.uuidString, "date": entry.date, "whole": entry.isWhole], forKey: key)
    }

    static func forget() { UserDefaults.standard.removeObject(forKey: key) }

    /// The first change ever made in this diary tells it apart from the one before an erase.
    static func diaryID(in store: StoreEngine) throws -> UUID? {
        try store.history(of: Preferences.self, Preferences.recordID).first?.operation?.id
    }
}
