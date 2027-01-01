import CoreData
import Foundation
import TrackerDomain
import TrackerStore

/// Turns typed errors into one plain sentence with the way out.
enum UserMessage {
    /// `fallback` replaces the words for an error nobody expected. They are about saving, and not everything is.
    static func text(for error: any Error, otherwise fallback: String? = nil) -> String {
        switch error {
        case StoreError.conflict, StoreError.newerChangeExists: tr("error.conflict")
        case StoreError.notFound: tr("error.notFound")
        case StoreError.alreadyUndone: tr("error.alreadyUndone")
        case StoreError.newerPayload, DatabaseError.unknownKind, DatabaseError.newerVersion: tr("error.newerVersion")
        case DiaryError.nothingToChange: tr("error.nothingToChange")
        case DiaryError.emptyMeal: tr("error.emptyMeal")
        case DiaryError.invalidAmount: tr("error.invalidAmount")
        case DiaryError.exceedsBatch(_, _, let available):
            available.isPositive
                ? tr("error.exceedsBatch", Display(preferences: Preferences()).percent(available)) : tr("error.batchFinished")
        case DiaryError.reservedByPlan(_, let free):
            free.isPositive
                ? tr("error.batchPartlyReserved", Display(preferences: Preferences()).percent(free)) : tr("error.batchReserved")
        case DiaryError.batchPortionUnresolved: tr("error.batchPortionUnresolved")
        case DiaryError.invalidTransition: tr("error.invalidTransition")
        case DiaryError.undoExceedsBatch: tr("error.undoExceedsBatch")
        case DiaryError.undoLosesPortion: tr("error.undoLosesPortion")
        case DiaryError.batchChanged: tr("error.batchChanged")
        case CocoaError.fileWriteOutOfSpace: tr("error.diskFull")
        default:
            switch DatabaseTrouble(error) {
            case .full: tr("error.diskFull")
            case .damaged: tr("error.damaged")
            case nil: fallback ?? tr("error.unexpected")
            }
        }
    }
}

/// What SQLite says about a file. SwiftData passes it on, as the error itself or inside one of its own.
enum DatabaseTrouble {
    case full, damaged

    init?(_ error: any Error) {
        let error = error as NSError
        switch error.domain == NSSQLiteErrorDomain ? error.code : error.userInfo[NSSQLiteErrorDomain] as? Int {
        // No room to write, or not even for the helper file that every write needs.
        case 13, 4618: self = .full
        case 26: self = .damaged
        case let code? where code & 0xFF == 11: self = .damaged
        default: return nil
        }
    }
}
