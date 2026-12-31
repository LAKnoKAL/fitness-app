import Foundation

/// Pictures of unfinished drafts. They are encrypted while the phone is locked, stay out of backups, and go as soon
/// as the draft is confirmed, discarded or a week old.
public struct DraftPictures: Sendable {
    private let directory: URL

    /// Lives inside the diary folder, so deleting the diary deletes the pictures as well.
    public init(diary: URL) { directory = diary.appending(path: "Drafts", directoryHint: .isDirectory) }

    /// Afterwards the draft has exactly these. A picture that was taken out of the message is deleted at once.
    public func save(_ files: [String: Data], for draft: UUID) throws {
        guard !files.isEmpty else { return try remove(draft) }
        try ProtectedDirectory.prepare(directory, protection: .complete)
        try ProtectedDirectory.prepare(folder(draft), protection: .complete)
        for (name, data) in files { try ProtectedDirectory.write(data, to: file(name, draft), protection: .complete) }
        let wanted = Set(files.keys.map { file($0, draft).lastPathComponent })
        for old in try FileManager.default.contentsOfDirectory(at: folder(draft), includingPropertiesForKeys: nil)
        where !wanted.contains(old.lastPathComponent) {
            try FileManager.default.removeItem(at: old)
        }
    }

    /// `nil` when the file is gone, which is not an error: a draft stays useful without its picture.
    public func read(_ name: String, of draft: UUID) -> Data? { try? Data(contentsOf: file(name, draft)) }

    public func remove(_ draft: UUID) throws { try ProtectedDirectory.remove(folder(draft)) }

    /// Deletes everything that belongs to no draft in `keeping`.
    public func removeAll(except keeping: Set<UUID>) throws {
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return }
        for folder in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if let id = UUID(uuidString: folder.lastPathComponent), keeping.contains(id) { continue }
            try FileManager.default.removeItem(at: folder)
        }
    }

    private func folder(_ draft: UUID) -> URL { directory.appending(path: draft.uuidString, directoryHint: .isDirectory) }

    /// The last path component only, so a name can never point outside the folder of its draft.
    private func file(_ name: String, _ draft: UUID) -> URL {
        folder(draft).appending(path: URL(filePath: name).lastPathComponent, directoryHint: .notDirectory)
    }
}
