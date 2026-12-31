import Foundation

/// Creates directories for personal data: encrypted by the phone and left out of backups.
public enum ProtectedDirectory {
    public enum Protection: Sendable {
        /// Unreadable while locked. For photos, exports and the share inbox.
        case complete
        /// Unreadable between a restart of the phone and its first unlock, and readable from then on. For the diary: a
        /// button on an alert starts the app in the background, where the phone may be locked again before it is open.
        case afterFirstUnlock

        var fileProtection: FileProtectionType {
            switch self {
            case .complete: .complete
            case .afterFirstUnlock: .completeUntilFirstUserAuthentication
            }
        }

        var writingOptions: Data.WritingOptions {
            #if os(iOS)
            [.atomic, self == .complete ? .completeFileProtection : .completeFileProtectionUntilFirstUserAuthentication]
            #else
            .atomic
            #endif
        }
    }

    public static func prepare(_ directory: URL, protection: Protection) throws {
        if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            try protect(directory, protection)
        } else {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: protection.fileProtection]
            )
        }
        // Excluding the directory covers the database sidecars and everything added later.
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    /// Sets the class of something that is there already, such as a file that a framework has made.
    public static func protect(_ item: URL, _ protection: Protection) throws {
        #if os(iOS)
        try FileManager.default.setAttributes(
            [.protectionKey: protection.fileProtection], ofItemAtPath: item.path(percentEncoded: false)
        )
        #endif
    }

    /// Replaces the file in one step, encrypted from its first byte.
    public static func write(_ data: Data, to file: URL, protection: Protection) throws {
        try data.write(to: file, options: protection.writingOptions)
    }

    public static func isExcludedFromBackup(_ url: URL) throws -> Bool {
        try URL(fileURLWithPath: url.path(percentEncoded: false))
            .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
    }

    public static func remove(_ directory: URL) throws {
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return }
        try FileManager.default.removeItem(at: directory)
    }
}
