import CryptoKit
import Foundation
import Observation
import TrackerDomain
import TrackerInbox
import TrackerStore

/// Food on its way into the diary: pictures and notes taken here or shared from other apps, not confirmed yet.
/// Everything stays on this phone, counts as nothing, and goes after a week.
@Observable
final class DraftModel: DiaryService {
    struct Summary: Identifiable, Hashable, Sendable {
        let id: UUID
        let createdAt: Date
        let note: String?
        let pictureCount: Int
        let isShared: Bool
    }

    /// A draft with its pictures, in the order they were added.
    struct Content: Sendable {
        let draft: AssistantDraft
        let pictures: [(id: String, data: Data)]
    }

    /// Newest first.
    private(set) var open: [Summary] = []
    private var pictures: DraftPictures?
    private var inbox: SharedInbox?

    func start(in app: AppModel) async {
        pictures = DraftPictures(diary: app.diaryDirectory)
        inbox = app.sharedInbox
        await collectShared(in: app)
        await tidy(in: app)
        await reload(in: app)
    }

    func becameActive(in app: AppModel) async {
        await collectShared(in: app)
        await tidyUnlessInUse(in: app)
        await reload(in: app)
    }

    /// The last entry can no longer be taken back with one tap, so the draft behind it is not needed any more.
    func undoOfferEnded(in app: AppModel) async { await tidyUnlessInUse(in: app) }

    /// An open conversation offers to take back what it saved, and the draft comes back with it. It tidies up when it closes.
    private func tidyUnlessInUse(in app: AppModel) async {
        if app.router.sheet == nil { await tidy(in: app) }
    }

    func diaryChanged(in app: AppModel) async { await reload(in: app) }

    func erase() async throws {
        open = []
        try pictures?.removeAll(except: [])
        try inbox?.removeAll()
    }

    private func reload(in app: AppModel) async {
        let now = app.clock.now
        let drafts = try? await app.load { store in
            try store.fetch(AssistantDraft.self, RecordQuery(statuses: AssistantDraft.openStatuses)).map(\.value)
        }
        guard let drafts else { return }
        open = drafts.filter { !$0.isExpired(at: now) }.sorted { $0.createdAt > $1.createdAt }.map {
            Summary(
                id: $0.id, createdAt: $0.createdAt, note: $0.content.note, pictureCount: $0.content.assets.count,
                isShared: $0.origin == .shared
            )
        }
    }

    // MARK: Shared from other apps

    /// Moves what the Share extension left into the diary's own drafts. The draft takes over the identity of the shared
    /// item, so an interruption halfway never makes two of them.
    private func collectShared(in app: AppModel) async {
        guard let inbox, let items = try? inbox.pending() else { return }
        for item in items {
            guard let data = try? inbox.pictures(of: item) else { continue }
            let named = data.enumerated().map { (id: "img-\($0.offset + 1)", data: $0.element) }
            let isKept = await keep(
                AssistantDraft(
                    id: item.id, origin: .shared,
                    content: .init(mode: .log, note: item.text, assets: Self.assets(named)), createdAt: item.createdAt
                ),
                pictures: named, in: app
            )
            if isKept { try? inbox.remove(item.id) }
        }
        try? inbox.removeExpired(before: app.clock.now.addingTimeInterval(-AssistantDraft.lifetime))
    }

    // MARK: Keeping

    /// Each name once, as there is one file for it.
    private static func assets(_ pictures: [(id: String, data: Data)]) -> [DraftAsset] {
        pictures.compactMap { picture in
            let mark = SHA256.hash(data: picture.data).prefix(8).map { String(format: "%02x", $0) }.joined()
            return DraftAsset(id: picture.id, fileName: picture.id + ".jpg", mark: mark)
        }.reduce(into: []) { found, asset in if !found.contains(where: { $0.id == asset.id }) { found.append(asset) } }
    }

    /// Stores a new draft, or brings the pictures and the note of an open one up to date. False when it could not be stored.
    @discardableResult
    func keep(_ draft: AssistantDraft, pictures data: [(id: String, data: Data)], in app: AppModel) async -> Bool {
        do {
            try pictures?.save(Dictionary(data.map { ($0.id + ".jpg", $0.data) }, uniquingKeysWith: { _, last in last }), for: draft.id)
            try await app.update(isUpkeep: true) { store in
                var transaction = DiaryTransaction(action: .saveDraft, isUserVisible: false)
                if let known = try store.find(AssistantDraft.self, draft.id) {
                    var changed = known.value
                    guard changed.isOpen else { return nil }
                    try changed.edit { content in
                        content.mode = draft.content.mode
                        content.note = draft.content.note
                        content.laterWords = draft.content.laterWords
                        content.day = draft.content.day
                        content.assets = draft.content.assets
                    }
                    guard changed != known.value else { return nil }
                    try transaction.update(changed, expecting: known.revision)
                } else {
                    try transaction.create(draft)
                }
                return transaction
            }
            await reload(in: app)
            return true
        } catch {
            return false
        }
    }

    /// Draft made from pictures in a conversation, with everything that was said about them, and the day it is for.
    @discardableResult
    func keep(
        _ id: UUID, mode: AssistantMode, note: String?, laterWords: [String] = [], day: LocalDate? = nil,
        pictures: [(id: String, data: Data)], in app: AppModel
    ) async -> Bool {
        await keep(
            AssistantDraft(
                id: id, origin: .photo,
                content: .init(mode: mode, note: note, laterWords: laterWords, day: day, assets: Self.assets(pictures)),
                createdAt: app.clock.now
            ),
            pictures: pictures, in: app
        )
    }

    func content(of id: UUID, in app: AppModel) async throws -> Content? {
        guard let draft = try await app.load({ try $0.find(AssistantDraft.self, id)?.value }), draft.isOpen else { return nil }
        return Content(draft: draft, pictures: draft.content.assets.compactMap { asset in
            pictures?.read(asset.fileName, of: id).map { (asset.id, $0) }
        })
    }

    /// Records how an analysis goes, so an answer is kept when the app closes in between.
    func change(_ id: UUID, in app: AppModel, _ edit: @escaping @Sendable (inout AssistantDraft) throws -> Void) async {
        _ = try? await app.update(isUpkeep: true) { store in
            guard let known = try store.find(AssistantDraft.self, id) else { return nil }
            var changed = known.value
            try edit(&changed)
            guard changed != known.value else { return nil }
            var transaction = DiaryTransaction(action: .saveDraft, isUserVisible: false)
            try transaction.update(changed, expecting: known.revision)
            return transaction
        }
    }

    /// The person does not want it. Its words and pictures go at once.
    func discard(_ id: UUID, in app: AppModel) async {
        // An analysis of it would only cost, and nobody could stop it any more.
        app.cloud.cancel(id)
        try? await app.purge(AssistantDraft.self) { $0.id == id && $0.isOpen }
        // One that became an entry stays until `tidy`: it comes back when the entry is taken back.
        let isKept = (try? await app.load { try $0.find(AssistantDraft.self, id) != nil }) ?? true
        if !isKept { try? pictures?.remove(id) }
        await reload(in: app)
    }

    /// Removes for good what nobody needs any more: drafts that are finished or older than a week, with their words and
    /// pictures, and lines that the conversation no longer shows. A draft whose entry can be taken back with one tap stays
    /// for that long, because it comes back as well. Drafts that an earlier run left waiting for an answer are freed.
    func tidy(in app: AppModel) async {
        let now = app.clock.now, running = Set(app.cloud.running.keys)
        let undoable = app.undoOffer.map { AssistantDraft.Status.applied(operationID: $0.id) }
        try? await app.purge(AssistantDraft.self) { draft in
            !running.contains(draft.id) && !draft.needsAssets(at: now) && draft.status != undoable
        }
        try? await app.purge(AssistantMessage.self) { $0.isExpired(at: now) }
        guard let drafts = try? await app.load({ try $0.fetch(AssistantDraft.self) }) else { return }
        for known in drafts where known.value.status == .analysing && !running.contains(known.id) {
            var changed = known.value
            changed.cancelAnalysis()
            _ = try? await app.update(isUpkeep: true) { [changed] _ in
                var transaction = DiaryTransaction(action: .saveDraft, isUserVisible: false)
                try transaction.update(changed, expecting: known.revision)
                return transaction
            }
        }
        try? pictures?.removeAll(except: Set(drafts.map(\.id)))
    }
}
