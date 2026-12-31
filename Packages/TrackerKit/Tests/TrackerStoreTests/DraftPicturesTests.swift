import Foundation
import Testing
import TrackerStore

@Suite struct DraftPicturesTests {
    private func inTemporaryDiary(_ body: (URL, DraftPictures) throws -> Void) throws {
        let diary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: diary) }
        try body(diary, DraftPictures(diary: diary))
    }

    @Test func picturesAreKeptPerDraftAndLeftOutOfBackups() throws {
        try inTemporaryDiary { diary, pictures in
            let one = UUID(), two = UUID()
            try pictures.save(["img-1.jpg": Data([1]), "img-2.jpg": Data([2])], for: one)
            try pictures.save(["img-1.jpg": Data([3])], for: two)
            #expect(pictures.read("img-2.jpg", of: one) == Data([2]))
            #expect(pictures.read("img-1.jpg", of: two) == Data([3]))
            #expect(pictures.read("img-9.jpg", of: one) == nil)
            #expect(try ProtectedDirectory.isExcludedFromBackup(diary.appending(path: "Drafts")))
        }
    }

    @Test func finishedDraftsLeaveNothingBehind() throws {
        try inTemporaryDiary { diary, pictures in
            let open = UUID(), done = UUID()
            try pictures.save(["img-1.jpg": Data([1])], for: open)
            try pictures.save(["img-1.jpg": Data([2])], for: done)
            try pictures.removeAll(except: [open])
            #expect(pictures.read("img-1.jpg", of: open) != nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: diary.appending(path: "Drafts").path()) == [open.uuidString])
            try pictures.remove(open)
            try pictures.remove(open)
            #expect(pictures.read("img-1.jpg", of: open) == nil)
        }
    }

    /// One of two photos is taken out of the message again.
    @Test func aRemovedPictureIsDeletedAtOnce() throws {
        try inTemporaryDiary { diary, pictures in
            let draft = UUID(), other = UUID()
            try pictures.save(["img-1.jpg": Data([1]), "img-2.jpg": Data([2])], for: draft)
            try pictures.save(["img-1.jpg": Data([3])], for: other)
            try pictures.save(["img-2.jpg": Data([4])], for: draft)
            #expect(pictures.read("img-1.jpg", of: draft) == nil && pictures.read("img-2.jpg", of: draft) == Data([4]))
            #expect(pictures.read("img-1.jpg", of: other) == Data([3]))
            try pictures.save([:], for: draft)
            #expect(try FileManager.default.contentsOfDirectory(atPath: diary.appending(path: "Drafts").path()) == [other.uuidString])
        }
    }

    /// Names come from other apps. None of them may reach the diary next to the drafts.
    @Test func aNameCannotPointOutsideItsDraft() throws {
        try inTemporaryDiary { diary, pictures in
            let draft = UUID()
            try pictures.save(["../../escape.jpg": Data([1])], for: draft)
            #expect(!FileManager.default.fileExists(atPath: diary.appending(path: "escape.jpg").path()))
            #expect(pictures.read("escape.jpg", of: draft) == Data([1]))
        }
    }

    @Test func nothingIsCreatedWithoutPictures() throws {
        try inTemporaryDiary { diary, pictures in
            try pictures.save([:], for: UUID())
            try pictures.removeAll(except: [])
            #expect(!FileManager.default.fileExists(atPath: diary.path()))
        }
    }
}
