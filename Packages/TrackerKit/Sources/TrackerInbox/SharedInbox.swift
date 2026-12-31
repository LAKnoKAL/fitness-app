import Foundation

/// Something handed over from another app: pictures, text, or both. A draft, never a diary entry.
public struct SharedItem: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public var text: String?
    /// File names inside the item's own folder, in the order they were shared.
    public var pictures: [String]
}

/// Folder in the app group where the Share extension leaves drafts for the app.
///
/// An item becomes visible in one step, by moving a finished folder into place, so the app never reads a
/// half-written one. Everything is encrypted while the phone is locked and stays out of backups.
public struct SharedInbox: Sendable {
    public enum Limits {
        public static let pictures = 10
        public static let textLength = 20_000
    }

    public enum Problem: Error, Sendable, Equatable { case nothingToSave, tooManyPictures }

    public let directory: URL
    private var items: URL { directory.appending(path: "Items", directoryHint: .isDirectory) }
    private var unfinished: URL { directory.appending(path: "Unfinished", directoryHint: .isDirectory) }
    private static let manifest = "item.json"

    public init(directory: URL) { self.directory = directory }

    /// `nil` when the app group is missing from the signing profile.
    public init?(appGroup: String) {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        self.init(directory: container.appending(path: "Inbox", directoryHint: .isDirectory))
    }

    // MARK: Writing

    @discardableResult
    public func save(text: String?, pictures: [Data], at now: Date, id: UUID = UUID()) throws -> SharedItem {
        let trimmed = text.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Limits.textLength)) } ?? ""
        guard !trimmed.isEmpty || !pictures.isEmpty else { throw Problem.nothingToSave }
        guard pictures.count <= Limits.pictures else { throw Problem.tooManyPictures }
        try prepare(items)
        try prepare(unfinished)
        let names = pictures.indices.map { "picture-\($0 + 1).jpg" }
        let item = SharedItem(id: id, createdAt: now, text: trimmed.isEmpty ? nil : trimmed, pictures: names)
        let work = unfinished.appending(path: id.uuidString, directoryHint: .isDirectory)
        try prepare(work)
        do {
            for (name, picture) in zip(names, pictures) { try write(picture, to: work.appending(path: name)) }
            try write(JSONEncoder().encode(item), to: work.appending(path: Self.manifest))
            try FileManager.default.moveItem(at: work, to: folder(of: id))
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
        return item
    }

    // MARK: Reading

    /// Oldest first. A folder without a readable manifest is skipped.
    public func pending() throws -> [SharedItem] {
        guard FileManager.default.fileExists(atPath: items.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: items, includingPropertiesForKeys: nil)
            .compactMap { folder in
                guard let data = try? Data(contentsOf: folder.appending(path: Self.manifest)),
                      let item = try? JSONDecoder().decode(SharedItem.self, from: data),
                      item.id.uuidString == folder.lastPathComponent else { return nil }
                return item
            }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }

    /// Only names listed in the manifest are read, so a stray file can never be picked up.
    public func pictures(of item: SharedItem) throws -> [Data] {
        try item.pictures.map { name in
            try Data(contentsOf: folder(of: item.id).appending(path: URL(filePath: name).lastPathComponent))
        }
    }

    // MARK: Removing

    public func remove(_ id: UUID) throws {
        let folder = folder(of: id)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    public func removeAll() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    /// Clears abandoned writes, items nobody opened for a while, and folders that cannot be read any more.
    public func removeExpired(before cutoff: Date) throws {
        let pending = try pending()
        for item in pending where item.createdAt < cutoff { try remove(item.id) }
        try removeFolders(in: unfinished, before: cutoff)
        try removeFolders(in: items, before: cutoff, except: Set(pending.map(\.id.uuidString)))
    }

    private func removeFolders(in directory: URL, before cutoff: Date, except names: Set<String> = []) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        for folder in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])
        where !names.contains(folder.lastPathComponent) {
            let created = try folder.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast
            if created < cutoff { try FileManager.default.removeItem(at: folder) }
        }
    }

    // MARK: Files

    private func folder(of id: UUID) -> URL { items.appending(path: id.uuidString, directoryHint: .isDirectory) }

    private func prepare(_ url: URL) throws {
        var attributes: [FileAttributeKey: Any] = [:]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var copy = url
        try copy.setResourceValues(values)
    }

    private func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
