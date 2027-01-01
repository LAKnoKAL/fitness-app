import CoreData
import Foundation
import Testing
import TrackerDomain
import TrackerStore
@testable import Tracker

/// Errors in the words of the person who has to do something about them.
@MainActor
@Suite struct UserMessageTests {
    /// SQLite has numbers of its own for a full phone. "Try again" is no help there.
    @Test func aFullPhoneIsNamedWhoeverNoticesIt() {
        let errors: [any Error] = [
            CocoaError(.fileWriteOutOfSpace), NSError(domain: NSSQLiteErrorDomain, code: 13),
            NSError(domain: NSCocoaErrorDomain, code: 256, userInfo: [NSSQLiteErrorDomain: 4618]),
        ]
        for error in errors {
            #expect(UserMessage.text(for: error) == tr("error.diskFull"))
            #expect(PillMessage.text(for: error) == tr("error.diskFull"))
        }
        let unknown = NSError(domain: NSCocoaErrorDomain, code: 256)
        #expect(UserMessage.text(for: unknown) == tr("error.unexpected"))
        #expect(UserMessage.text(for: unknown, otherwise: tr("error.notOpened")) == tr("error.notOpened"))
        #expect(UserMessage.text(for: errors[1], otherwise: tr("error.notOpened")) == tr("error.diskFull"))
    }

    @Test func aDamagedFileAndANewerOneAreNotConfused() {
        // 779 is 11 with a detail: a broken index.
        for code in [11, 26, 779] {
            #expect(UserMessage.text(for: NSError(domain: NSSQLiteErrorDomain, code: code)) == tr("error.damaged"))
        }
        #expect(UserMessage.text(for: DatabaseError.newerVersion) == tr("error.newerVersion"))
        #expect(UserMessage.text(for: DatabaseError.unknownKind("mood")) == tr("error.newerVersion"))
    }

    /// diary-33: half of a shake is there, but a plan holds it. "Nothing is left, make a new one" was wrong advice.
    @Test func aReservedPortionIsNotAFinishedOne() {
        let id = UUID()
        let errors: [DiaryError] = [
            .reservedByPlan(batchID: id, free: 0), .reservedByPlan(batchID: id, free: Rational(1, 4)),
            .exceedsBatch(batchID: id, requested: 1, available: 0), .exceedsBatch(batchID: id, requested: 1, available: Rational(1, 4)),
        ]
        let texts = errors.map { UserMessage.text(for: $0) }
        #expect(Set(texts).count == errors.count && !texts.contains { $0.contains("⟦") || $0 == tr("error.unexpected") })
        #expect(texts[1].contains("25"))
    }

    @Test func everyReasonToRefuseAnUndoSaysWhatToDo() {
        let id = UUID()
        let errors: [any Error] = [
            DiaryError.undoExceedsBatch(id), DiaryError.undoLosesPortion(id), DiaryError.batchChanged(id),
            StoreError.newerChangeExists([]), StoreError.alreadyUndone(id),
        ]
        let texts = errors.map { UserMessage.text(for: $0) }
        #expect(Set(texts).count == errors.count && !texts.contains(tr("error.unexpected")) && !texts.contains { $0.contains("⟦") })
    }
}
