import Foundation
import TrackerDomain

/// What went wrong with a file, and that the diary is as it was.
enum TransferMessage {
    static func text(for error: any Error) -> String {
        switch error {
        case ArchiveError.tooLarge(_, let limit): tr("transfer.error.tooLarge", limit >> 20)
        case ArchiveError.notAnArchive: tr("transfer.error.notAnArchive")
        case ArchiveError.truncated: tr("transfer.error.truncated")
        case ArchiveError.damaged: tr("transfer.error.damaged")
        case ArchiveError.newerVersion: tr("transfer.error.newerVersion")
        case ArchiveError.checksumMismatch: tr("transfer.error.changed")
        case ArchiveError.unreadableRecord: tr("transfer.error.unreadableRecord")
        case ImportError.problemsNotAccepted: tr("transfer.error.problems")
        case ImportError.exceedsBatch: tr("transfer.error.exceedsBatch")
        case CocoaError.fileReadNoSuchFile, CocoaError.fileReadNoPermission, CocoaError.fileReadUnknown: tr("transfer.error.unreadable")
        default: UserMessage.text(for: error)
        }
    }
}
