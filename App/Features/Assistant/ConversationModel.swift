import Foundation
import Observation
import TrackerDomain

/// A conversation with the diary. Replies are worked out on the phone and stay proposals until confirmed.
@Observable
final class ConversationModel {
    /// Something the person said or showed, and what came of it.
    @Observable
    final class Turn: Identifiable {
        let message: ConversationMessage
        /// Everything that was shown and said for the reply so far.
        fileprivate(set) var subject: Subject
        fileprivate(set) var reply: Reply?
        /// Set once the turn is settled: what was saved, in one line.
        fileprivate(set) var outcome: Outcome?
        /// Server that is working on this turn.
        fileprivate(set) var analysing: String?
        /// Why the last analysis gave nothing. The phone's own reply stays usable.
        fileprivate(set) var analysisProblem: String?
        /// What the assistant asks about its answer, and what looks wrong in it.
        fileprivate(set) var notes: AnalysisNotes?
        /// The assistant's own words about its answer.
        var remarks: [String] { notes?.remarks ?? [] }
        /// Words that had no place in the entry.
        fileprivate(set) var unused: [String] = []
        var id: UUID { message.id }
        var pictures: [Picture] { subject.pictures }
        var draftID: UUID? { subject.draftID }

        fileprivate init(_ message: ConversationMessage, about subject: Subject = Subject()) {
            self.message = message
            self.subject = subject
        }
    }

    /// What a reply is about. It goes on from line to line with the review, so that nothing said or shown before is forgotten.
    struct Subject {
        fileprivate(set) var pictures: [Picture] = []
        /// What the person said about it, oldest first. Agreement is not among it: reading it again never saves anything.
        fileprivate(set) var words: [String] = []
        fileprivate(set) var mode: AssistantMode?
        /// Keeps the pictures and the words until the entry is settled.
        fileprivate(set) var draftID: UUID?
        /// Scanned on its own just before these pictures were taken, so it belongs to the pack in them.
        fileprivate(set) var scannedBarcode: String?
        /// Set when the pictures are older than this conversation, or were added for another day. The food belongs there.
        fileprivate(set) var takenAt: Date?
        /// The person saw how the pictures were read and asked for another way.
        fileprivate(set) var isReadingChosen = false
        /// The person said in words what the pictures show, so they are not read again.
        fileprivate(set) var isDescribed = false
        /// The other version: an answer that came after the person went on, or their own entry while that answer is shown.
        fileprivate(set) var other: (reply: Reply, notes: AnalysisNotes?)?
        fileprivate(set) var showsAnswer = false

        /// All of it as one text, for whoever reads it at once.
        var text: String { words.joined(separator: "\n") }
    }

    struct Outcome: Equatable {
        var text: String
        /// Newest last. Empty when nothing was stored.
        var operationIDs: [UUID]
        var isUndone = false

        /// One of several entries was taken back. The others keep their line.
        fileprivate mutating func remove(_ operationID: UUID) {
            var lines = text.components(separatedBy: "\n")
            if let index = operationIDs.firstIndex(of: operationID), lines.count == operationIDs.count {
                lines.remove(at: index)
                text = lines.joined(separator: "\n")
            }
            operationIDs.removeAll { $0 == operationID }
        }
    }

    enum Reply {
        case entries([MealReview])
        case label(LabelReview)
        case order(OrderReview)
        case change(ChangeProposal)
        case question(ConversationQuestion)
        case weight(kilograms: Rational, at: Date)
        case daySummary(LocalDate)
        /// Nothing on the phone recognises a plate, so the person says what is on it.
        case plate
        case needsMenu
        case needsPicture
        case medicine
        /// Nobody on this phone has met this barcode yet.
        case unknownBarcode(String)
        /// Only a saved entry can be divided between two times.
        case saveFirst
        case nothing(ConversationReply.Reason)
        case failed(String)
        /// The review went on in a later turn.
        case moved
    }

    /// Earlier lines, oldest first. They stay readable, but nothing in them can be confirmed again.
    private(set) var history: [AssistantMessage] = []
    private(set) var turns: [Turn] = []
    var text = ""
    /// Chosen by the person. `nil` lets the words and pictures decide.
    var mode: AssistantMode?
    /// What the words and pictures look like so far.
    private(set) var suggestedMode: AssistantMode?
    /// Pictures of the message being written.
    private(set) var attachments: [Picture] = []
    /// How many are still being prepared. The message waits for them.
    private(set) var preparing = 0
    private(set) var problem: String?
    /// A draft is on its way from the disk.
    private(set) var isOpening = false
    /// Entry the last change was about, so "а ні, 150" finds it.
    private var focusedMealID: UUID?
    private var draftID: UUID?
    private var pictureCount = 0
    /// Scanned just before the label is photographed. Only the next message can use it.
    private var scannedBarcode: String?
    /// When the pictures of an opened draft were taken or shared.
    private var takenAt: Date?
    /// Reviews that belong to an earlier line. An order stays open for more dishes after some are saved.
    private var settledReviews: Set<UUID> = []
    @ObservationIgnored private weak var drafts: DraftModel?
    /// Lines whose pictures or words could not be stored. Closing would lose them.
    private var notKept: Set<UUID> = []

    private static let historyLimit = 30

    init(focusedMealID: UUID? = nil, mode: AssistantMode? = nil) {
        self.focusedMealID = focusedMealID
        self.mode = mode
    }

    var isBusy: Bool { turns.last.map { $0.reply == nil && $0.outcome == nil } ?? false }
    var room: Int { max(0, FoodAnalysisRequest.Limits.inputs - attachments.count - preparing) }
    var canSend: Bool {
        !isBusy && preparing == 0 && (!attachments.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func loadHistory(in app: AppModel) async {
        let since = app.clock.now.addingTimeInterval(-2 * 86_400), known = Set(turns.map(\.id))
        history = ((try? await app.load { store in
            try store.fetch(AssistantMessage.self, RecordQuery(instants: since..<Date.distantFuture)).map(\.value)
        }) ?? []).filter { !known.contains($0.id) }.sorted { $0.createdAt < $1.createdAt }.suffix(Self.historyLimit)
    }

    // MARK: Pictures

    /// Adds pictures to the message being written. They are kept in a draft at once, so nothing is lost if the app closes.
    func attach(_ raw: [Data], in app: AppModel) async {
        problem = raw.count > room ? tr("picture.tooMany", FoodAnalysisRequest.Limits.inputs) : nil
        // The names are given out before the first wait. More pictures can arrive while these are being prepared.
        let taken = raw.prefix(room).map { data -> (number: Int, data: Data) in
            pictureCount += 1
            return (pictureCount, data)
        }
        preparing += taken.count
        for (number, data) in taken {
            if let prepared = await Picture.prepared(data), let picture = Picture(id: "img-\(number)", data: prepared) {
                attachments.append(picture)
            } else {
                problem = tr("picture.unreadable")
            }
            preparing -= 1
        }
        attachments.sort { Self.number($0) < Self.number($1) }
        await keepDraft(in: app)
        await suggestFromPictures()
    }

    private static func number(_ picture: Picture) -> Int { Int(picture.id.dropFirst(4)) ?? 0 }

    func detach(_ picture: Picture, in app: AppModel) async {
        attachments.removeAll { $0.id == picture.id }
        if attachments.isEmpty, let draftID {
            self.draftID = nil
            // The day belonged to the picture. Words that came with it keep it.
            if text.isEmpty { takenAt = nil }
            await app.drafts.discard(draftID, in: app)
        } else {
            await keepDraft(in: app)
        }
        await suggestFromPictures()
    }

    /// A picture was turned, cropped or covered.
    func picturesChanged(in app: AppModel) async {
        await keepDraft(in: app)
        await suggestFromPictures()
    }

    /// Also called when the screen closes, because words that were not sent yet belong to the pictures.
    func keepDraft(in app: AppModel) async {
        guard !attachments.isEmpty else { return }
        let id = draftID ?? UUID(), note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        draftID = id
        let isKept = await app.drafts.keep(
            id, mode: mode ?? suggestedMode ?? .log, note: note.isEmpty ? nil : note, day: day(of: takenAt, in: app),
            pictures: attachments.map { ($0.id, $0.data) }, in: app
        )
        if !isKept { problem = tr("assistant.draftNotKept") }
    }

    /// Pictures and words of a line, as they are now. Closing the app loses neither.
    private func keep(_ turn: Turn, in app: AppModel) async {
        // A settled line needs its draft no more, and must not bring it back.
        guard turn.outcome == nil, let draftID = turn.draftID else { return }
        let subject = turn.subject
        let isKept = await app.drafts.keep(
            draftID, mode: subject.mode ?? .log, note: subject.words.first, laterWords: Array(subject.words.dropFirst()),
            day: day(of: subject.takenAt, in: app),
            pictures: subject.pictures.map { ($0.id, $0.data) }, in: app
        )
        if isKept { notKept.remove(turn.id) } else { notKept.insert(turn.id) }
    }

    private func day(of takenAt: Date?, in app: AppModel) -> LocalDate { takenAt.map(app.calendar.localDate(of:)) ?? app.selectedDay }

    private func suggestFromPictures() async {
        guard !attachments.isEmpty else { return }
        suggestedMode = Self.suggestedMode(for: await Self.readings(of: attachments))
    }

    /// A pack of capsules states no calories to recognise it by, and still is no plate.
    private static func suggestedMode(for images: [RecognizedImage]) -> AssistantMode {
        let content = PictureContent(images)
        return content == .other && SupplementLabel.showsPills(images) ? .label : content.suggestedMode
    }

    /// A copied menu or nutrition table is read by the rules for photos. A sentence is not.
    private static func pasted(_ message: ConversationMessage) -> [RecognizedImage]? {
        let image = RecognizedImage(id: "text-1", text: message.text)
        let isRead = switch message.mode {
        // Somebody who chose what to order and pastes two dishes means a menu, however short it is.
        case .menu: MenuParser.parse([image]).dishes.contains { $0.price != nil || $0.portion != nil }
        case .label: LabelParser.read([image]).contains { !$0.panels.isEmpty }
        case .log, .correction, nil: image.lines.count >= 3 && PictureContent([image]) != .other
        }
        return isRead ? [image] : nil
    }

    private static func readings(of pictures: [Picture]) async -> [RecognizedImage] {
        var images: [RecognizedImage] = []
        for picture in pictures { if let reading = await picture.finishedReading() { images.append(reading) } }
        return images
    }

    /// Continues a draft from Today, or something another app shared.
    func open(draft id: UUID, in app: AppModel) async {
        isOpening = true
        defer { isOpening = false }
        drafts = app.drafts
        // Asked for before the draft is read: the answer can come while the phone is still reading the pictures.
        let running = app.cloud.running[id]
        do {
            guard let content = try await app.drafts.content(of: id, in: app) else {
                problem = tr("draft.gone")
                return
            }
            draftID = id
            text = content.draft.content.note ?? ""
            attachments = content.pictures.compactMap { Picture(id: $0.id, data: $0.data) }
            pictureCount = attachments.map(Self.number).max() ?? 0
            // Shared at lunch and opened in the evening, or added for the day before: the food belongs there.
            let created = content.draft.createdAt, day = content.draft.content.day ?? app.calendar.localDate(of: created)
            if day != app.today || app.clock.now.timeIntervalSince(created) > 3600 {
                takenAt = app.calendar.instant(on: day, at: app.calendar.localTime(of: created))
            }
            if content.draft.origin != .shared { mode = content.draft.content.mode }
            isOpening = false
            if await !resume(content.draft, running, in: app) {
                if case .failed(let code) = content.draft.status { problem = CloudText.failure(AnalysisFailure(code)) }
                await suggestFromPictures()
            }
        } catch {
            problem = UserMessage.text(for: error)
        }
    }

    // MARK: Barcodes

    func look(up code: String, in app: AppModel) async {
        guard let barcode = PackageBarcode.normalized(code) else {
            problem = tr("picture.barcodeWrong")
            return
        }
        problem = nil
        // A code scanned before this one belonged to another pack.
        scannedBarcode = nil
        let message = ConversationMessage(text: tr("picture.barcodeSaid", barcode), mode: .label), turn = Turn(message)
        turns.append(turn)
        await remember(.person, message.text, id: message.id, in: app)
        await find(barcode, for: turn, in: app)
    }

    /// The person has just allowed the search.
    func lookAgain(_ turn: Turn, _ barcode: String, in app: AppModel) async {
        turn.reply = nil
        await find(barcode, for: turn, in: app)
    }

    private func find(_ barcode: String, for turn: Turn, in app: AppModel) async {
        turn.analysisProblem = nil
        do {
            if let found = try await product(barcode, for: turn, in: app) {
                if !turn.pictures.isEmpty { for words in turn.subject.words { try await apply(words, to: found, of: turn, in: app) } }
                turn.reply = .entries([found])
                // Found after all, so the next label is of another pack.
                if scannedBarcode == barcode { scannedBarcode = nil }
            } else {
                turn.reply = unknown(barcode, turn)
            }
        } catch let failure as FoodLookupError {
            turn.analysisProblem = CloudText.failure(failure)
            turn.reply = unknown(barcode, turn)
        } catch {
            turn.reply = .failed(UserMessage.text(for: error))
        }
    }

    /// The label comes next, and the code belongs to it.
    private func unknown(_ barcode: String, _ turn: Turn) -> Reply {
        // A slow answer about one pack says nothing about the next one.
        if turns.last(where: { $0.message.mode == .label || !$0.pictures.isEmpty })?.id == turn.id { scannedBarcode = barcode }
        return .unknownBarcode(barcode)
    }

    /// What this phone knows under the code comes first, then the server, if it may be asked.
    private func product(_ barcode: String, for turn: Turn, in app: AppModel) async throws -> MealReview? {
        let now = app.clock.now, market = app.preferences.market
        if let known = try await app.load({ try KnownProduct.find(barcode, market: market, before: now, in: $0) }) {
            let review = review(of: known.food, link: known.link, usual: known.usualQuantity, for: turn, in: app)
            review.otherMarket = known.otherMarket
            return review
        }
        guard let found = try await app.cloud.product(barcode, in: app) else { return nil }
        let review = review(of: found, for: turn, in: app)
        review.offerProducts(barcode: barcode)
        return review
    }

    private func review(
        of food: FoodSnapshot, link: ComponentLink? = nil, usual: EnteredQuantity? = nil, for turn: Turn, in app: AppModel
    ) -> MealReview {
        let message = turn.message, draftID = turn.draftID
        var meal = app.blankMeal(origin: EntryOrigin(.label, requestID: draftID ?? message.id), at: turn.subject.takenAt)
        meal.components = [MealComponent(
            id: StableID.make("label-item", message.id.uuidString), food: food,
            portion: usual.map { Portion($0, evidence: QuantityEvidence(.habit), for: food) } ?? .unknown(for: food), link: link,
            assumptions: usual == nil ? [] : [ProposedItem.Assumption.usualAmount.rawValue]
        )]
        return MealReview(meal: meal, isPlan: isAhead(meal, in: app), operationID: message.operationID, draftID: draftID)
    }

    /// Nobody has eaten on a day that is still to come.
    private func isAhead(_ meal: MealEntry, in app: AppModel) -> Bool { app.calendar.localDate(of: meal.instant) > app.today }

    /// A usual meal instead of a menu. It is still reviewed before it counts.
    func take(_ meal: RepeatableMeal, for turn: Turn, in app: AppModel) {
        let blank = app.blankMeal()
        var entry = meal.makeEntry(at: blank.instant, slot: blank.slot, zoneID: blank.zoneID)
        entry.timePrecision = blank.timePrecision
        // "Підбери вечерю" at noon is about tonight, and "що з'їсти завтра на сніданок" about tomorrow.
        let said = entry.dated(by: turn.message.text, now: app.clock.now, calendar: app.calendar, selectedDay: app.selectedDay)
        turn.reply = .entries([MealReview(
            meal: said?.meal ?? entry, isPlan: said?.isPlan ?? isAhead(entry, in: app), operationID: turn.message.operationID, draftID: turn.draftID
        )])
    }

    // MARK: Asking

    func send(in app: AppModel) async {
        guard canSend else { return }
        await ask(takeMessage(), in: app)
    }

    /// Turns what was typed and attached into a line of the conversation, and leaves the field empty for the next one.
    private func takeMessage() -> Turn {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = Subject(
            pictures: attachments, words: words.isEmpty ? [] : [words], mode: mode ?? suggestedMode, draftID: draftID,
            scannedBarcode: attachments.isEmpty ? nil : scannedBarcode, takenAt: takenAt
        )
        let turn = Turn(ConversationMessage(text: words, mode: mode), about: subject)
        text = ""
        scannedBarcode = nil
        attachments = []
        (problem, draftID, mode, suggestedMode, takenAt) = (nil, nil, nil, nil, nil)
        return turn
    }

    /// Asks again with an answer to the question, in place of the question.
    func answer(_ option: ConversationQuestion.Option, of turn: Turn, in app: AppModel) async {
        turns.removeAll { $0.id == turn.id || $0.id == option.message.id }
        await ask(Turn(option.message, about: turn.subject), in: app)
    }

    /// The same words and pictures, read the way the person says.
    func ask(_ turn: Turn, as mode: AssistantMode?, in app: AppModel) async {
        turns.removeAll { $0.id == turn.id }
        var changed = turn.message
        changed.mode = mode
        let next = Turn(changed, about: turn.subject)
        (next.subject.mode, next.subject.isReadingChosen, next.subject.isDescribed) = (mode, true, false)
        await ask(next, in: app)
    }

    /// Once more after something went wrong.
    func retry(_ turn: Turn, in app: AppModel) async {
        turns.removeAll { $0.id == turn.id }
        await ask(Turn(turn.message, about: turn.subject), in: app)
    }

    /// A picture of a sent message was turned or cropped, so it is read once more. What the person checked or paid for stays, and
    /// the new reading waits beside it. A saved turn stays as it is.
    func reread(_ turn: Turn, in app: AppModel) async {
        guard turn.outcome == nil, turn.draftID != nil else { return }
        await keep(turn, in: app)
        guard !turn.subject.isDescribed else { return }
        let isKept = turn.notes != nil || turn.reviews.contains(where: \.isEdited), notUsed = turn.unused
        if !isKept { turn.reply = nil }
        turn.unused = []
        let read: Reply
        do {
            read = try await reply(to: await Self.readings(of: turn.pictures), of: turn, in: app)
        } catch {
            read = .failed(UserMessage.text(for: error))
        }
        if isKept {
            turn.unused = notUsed
            if read.isReview { (turn.subject.other, turn.subject.showsAnswer) = ((read, nil), false) }
        } else {
            (turn.reply, turn.notes) = (read, nil)
        }
    }

    private func ask(_ turn: Turn, isRead: Bool = false, in app: AppModel) async {
        drafts = app.drafts
        var message = turn.message
        let shows = !turn.pictures.isEmpty && !turn.subject.isDescribed, open = turn.pictures.isEmpty ? openTurn : nil
        turns.append(turn)
        if !isRead {
            await remember(
                .person, [turn.pictures.isEmpty ? nil : tr("picture.count", turn.pictures.count), message.text.isEmpty ? nil : message.text]
                    .compactMap(\.self).joined(separator: ". "),
                id: message.id, draftID: turn.draftID, in: app
            )
        }
        await keep(turn, in: app)
        if turn.pictures.isEmpty, let asked = turns.last(where: { $0.id != turn.id }), case .question(let question) = asked.reply,
           let answered = question.answered(by: message.text, now: app.clock.now, calendar: app.calendar) {
            // An answer that was typed instead of tapped.
            message = answered
            handOver(asked, to: turn)
        }
        do {
            if shows {
                turn.reply = try await reply(to: await Self.readings(of: turn.pictures), of: turn, in: app)
                giveBackCode(of: turn)
            } else if let pasted = Self.pasted(message) {
                // The words are the menu itself, so they are no note about it.
                turn.subject.words = []
                turn.reply = try await reply(to: pasted, of: turn, in: app)
            } else if let open, message.mode == nil || message.mode == .correction, try await answer(open, with: message, in: turn, in: app) {
                await keep(turn, in: app)
                return
            } else {
                turn.reply = try await reply(to: message, in: turn, in: app)
            }
        } catch {
            turn.reply = .failed(UserMessage.text(for: error))
        }
        await keep(turn, in: app)
    }

    /// The first photo of a label was blurred. The code is for the next one, until a label has used it.
    private func giveBackCode(of turn: Turn) {
        guard let code = turn.subject.scannedBarcode, scannedBarcode == nil || scannedBarcode == code else { return }
        switch turn.reply {
        case .plate, .nothing, .failed: scannedBarcode = code
        case .label(let label) where !label.isReadable: scannedBarcode = code
        case .unknownBarcode: break
        default: scannedBarcode = nil
        }
    }

    private func reply(to message: ConversationMessage, in turn: Turn, in app: AppModel) async throws -> Reply {
        // Pictures nobody could read were shown before, and these are the words for them, together with what was said then.
        let shown = turn.pictures.isEmpty ? unread(before: turn) : nil
        var whole = message
        if !turn.pictures.isEmpty, whole.mode == .log { whole.mode = nil }
        if let shown, !shown.subject.words.isEmpty { whole.text = shown.subject.text + "\n" + message.text }
        let reply = try await engine(in: app) { [whole] in $0.reply(to: whole) }
        if let order = lastOrder(naming: message.text, in: app), order.hear(message.text, in: app) {
            // A refused dish that is planned already leaves the diary. Another one is taken from the menu, with its size.
            if case .change = reply {} else { return .order(order) }
        }
        if case .nothing = reply, let label = labelWithoutValues(before: turn), case .label(let review) = label.reply {
            // "200 г", while the app still asks what the printed values refer to.
            review.waitingWords.append(message.text)
            handOver(label, to: turn)
            turn.unused = review.waitingWords
            return .label(review)
        }
        if let shown {
            switch reply {
            case .entries, .question, .change:
                handOver(shown, to: turn)
                turn.subject.isDescribed = true
            default: break
            }
        }
        let proposed = Self.reply(reply, to: whole, draftID: turn.draftID)
        date(proposed, like: turn, words: whole.text, in: app)
        return proposed
    }

    /// The last pictures that led to nothing. Words that follow are about them, until something else was logged.
    private func unread(before turn: Turn) -> Turn? {
        let last = turns.last { $0.id != turn.id && (!$0.pictures.isEmpty || $0.outcome != nil || !$0.reviews.isEmpty) }
        guard let last, last.outcome == nil, !last.pictures.isEmpty else { return nil }
        switch last.reply {
        case .plate, .nothing, .unknownBarcode, .failed: return last
        case .label(let label): return label.isReadable ? nil : last
        default: return nil
        }
    }

    private func labelWithoutValues(before turn: Turn) -> Turn? {
        guard let last = turns.last(where: { $0.id != turn.id }), case .label(let label) = last.reply, last.outcome == nil else { return nil }
        return label.isReadable && !label.hasComposition && !label.isSupplement ? last : nil
    }

    /// The order of this conversation after its dishes were saved, when the words name one of its dishes.
    private func lastOrder(naming words: String, in app: AppModel) -> OrderReview? {
        guard let order = turns.last(where: { $0.order != nil })?.order else { return nil }
        let answers = OrderAnswer.read(words, about: order.session, now: app.clock.now, calendar: app.calendar)
        let isAboutDishes = answers.allSatisfy { answer in
            switch answer {
            case .choose, .unclear: true
            case .decline(let name): name != nil
            case .size, .hoursToNextMeal, .another: false
            }
        }
        return answers.isEmpty || !isAboutDishes ? nil : order
    }

    /// The matter goes on in a later line, with everything that was shown and said for it.
    private func handOver(_ old: Turn, to new: Turn, withReply: Bool = false, addingWords: Bool = true) {
        let words = new.subject.words
        new.subject = old.subject
        if addingWords { new.subject.words += words }
        if withReply { (new.reply, new.notes) = (old.reply, old.notes) }
        old.subject = Subject()
        (old.reply, old.notes, old.unused) = (.moved, nil, [])
    }

    /// Words for an older picture, such as one that was shared at lunch. Unless they name a day or a meal themselves,
    /// the food belongs to the moment of the picture.
    private func date(_ reply: Reply, like turn: Turn, words: String, in app: AppModel) {
        guard let takenAt = turn.subject.takenAt, case .entries(let reviews) = reply else { return }
        let said = MomentParser.parse(words, now: app.clock.now, calendar: app.calendar), blank = app.blankMeal(at: takenAt)
        guard said.day == nil, said.time == nil, said.slot == nil, said.dayPart == nil else { return }
        for review in reviews where review.composer.isNew { review.date(like: blank, isPlan: isAhead(blank, in: app)) }
    }

    private func reply(to images: [RecognizedImage], of turn: Turn, in app: AppModel) async throws -> Reply {
        let message = turn.message, words = turn.subject.words
        // "Записати їжу" and "Виправити запис" say what the pictures are for. How to read them is up to what they show,
        // until the person has seen the result and says it differently.
        let isPurpose = !turn.subject.isReadingChosen && (message.mode == .log || message.mode == .correction)
        if message.mode == nil || isPurpose, let order = await nextPage(images, of: turn, in: app) { return .order(order) }
        switch (isPurpose ? nil : message.mode) ?? Self.suggestedMode(for: images) {
        case .menu:
            if message.mode == .menu, let order = await nextPage(images, of: turn, in: app) { return .order(order) }
            var first = message
            first.text = words.first ?? ""
            let order = OrderReview(images, message: first, draftID: turn.draftID, takenAt: turn.subject.takenAt)
            order.hearRequest(in: app)
            for later in words.dropFirst() { _ = order.hear(later, in: app) }
            await order.refresh(in: app)
            return .order(order)
        case .label:
            let meal = app.blankMeal(origin: EntryOrigin(.label, requestID: turn.draftID ?? message.id), at: turn.subject.takenAt)
            let review = LabelReview(
                images, meal: meal, isPlan: isAhead(meal, in: app), message: message, draftID: turn.draftID, today: app.today,
                market: app.preferences.market, scannedBarcode: turn.subject.scannedBarcode
            )
            // A supplement leads to Pills, and so does a box of medicine. Neither has a nutrition table to ask for, and the
            // code on it is nobody's business but the person's.
            if review.isSupplement {
                turn.unused = words
                return .label(review)
            }
            if !review.isReadable, SupplementLabel.showsPills(images) { return .medicine }
            // A photo of the bars alone is enough for a product somebody knows.
            if !review.isReadable, let barcode = Self.barcode(in: images) {
                await find(barcode, for: turn, in: app)
                if let reply = turn.reply { return reply }
            }
            review.waitingWords = words
            try await followLabel(review, of: turn, in: app)
            return .label(review)
        case .log, .correction:
            // What a plate shows is said in words, so the words are all there is to read.
            guard !message.text.isEmpty else { return .plate }
            var plain = message
            if plain.mode == .log { plain.mode = nil }
            let reply = try await engine(in: app) { [plain] in $0.reply(to: plain) }
            switch reply {
            case .entries, .question, .change: turn.subject.isDescribed = true
            default: break
            }
            let proposed = Self.reply(reply, to: message, draftID: turn.draftID)
            date(proposed, like: turn, words: message.text, in: app)
            return proposed
        }
    }

    /// "Додайте ще один знімок": the page joins the order that is on screen, with what was turned down and chosen there.
    private func nextPage(_ images: [RecognizedImage], of turn: Turn, in app: AppModel) async -> OrderReview? {
        guard !turn.pictures.isEmpty, let open = turns.last(where: { $0.id != turn.id && $0.reply?.isMoved != true }), open.outcome == nil,
              !open.pictures.isEmpty, let order = open.order, Self.suggestedMode(for: images) != .label,
              !MenuParser.parse(images).dishes.isEmpty else { return nil }
        let added = turn.subject
        handOver(open, to: turn)
        turn.subject.pictures += added.pictures
        // One draft holds all pages.
        await keep(turn, in: app)
        if let extra = added.draftID, extra != turn.draftID { await app.drafts.discard(extra, in: app) }
        order.add(images)
        for words in added.words where !order.hear(words, in: app) { turn.unused.append(words) }
        await order.refresh(in: app)
        return order
    }

    /// Values of a label were checked, typed in or grouped in another way.
    func labelChanged(_ turn: Turn, in app: AppModel) async {
        guard turn.outcome == nil, case .label(let review)? = turn.reply, !review.isSupplement else { return }
        try? await followLabel(review, of: turn, in: app)
    }

    /// Looks for the entry the label may correct, and uses the words that were said before there was anything to calculate with.
    private func followLabel(_ review: LabelReview, of turn: Turn, in app: AppModel) async throws {
        guard review.hasComposition else {
            turn.unused = review.waitingWords
            return
        }
        let found = review.isOneProduct ? review.products.first?.food : nil, context = try await context(in: app)
        review.offer(found.flatMap { context.entries(like: $0).first })
        let words = review.waitingWords
        guard !words.isEmpty else { return }
        (review.waitingWords, turn.unused) = ([], [])
        for line in words {
            if review.isCorrecting {
                try await correct(review, by: ConversationMessage(text: line), of: turn, in: app)
            } else {
                try await apply(line, to: review.entry, of: turn, in: app)
            }
        }
    }

    /// The one code in the pictures. With two of them nobody knows which pack is meant.
    private static func barcode(in images: [RecognizedImage]) -> String? {
        let codes = Set(images.flatMap(\.barcodes).compactMap { PackageBarcode.normalized($0.payload) })
        return codes.count == 1 ? codes.first : nil
    }

    /// Puts the values of a label into the entry that was logged before, with what was said about it since.
    func correct(_ turn: Turn) {
        guard case .label(let review)? = turn.reply, let correction = review.correction else { return }
        turn.reply = .change(correction.change)
    }

    /// "Було 200 г" while the label corrects yesterday's entry is about that entry.
    private func correct(_ review: LabelReview, by message: ConversationMessage, of turn: Turn, in app: AppModel) async throws {
        guard let correction = review.correction else { return }
        let change = correction.change
        if case .changed(let changed) = try await engine(in: app, focus: correction.entry.meal.id, { $0.context.reply(to: message, about: change) }) {
            review.take(changed)
            turn.unused += changed.unused
        } else {
            turn.unused.append(message.text)
        }
    }

    // MARK: Words about a review on screen

    /// The newest review or change that nobody confirmed yet. Words that follow are about it first.
    private var openTurn: Turn? {
        turns.last { $0.outcome == nil && ($0.openReview != nil || $0.order != nil || $0.openChange != nil) }
    }

    /// True when the words were about the review and it was changed, confirmed or dropped.
    private func answer(_ open: Turn, with message: ConversationMessage, in turn: Turn, in app: AppModel) async throws -> Bool {
        if let order = open.order, order.hear(message.text, in: app) {
            handOver(open, to: turn, withReply: true)
            return true
        }
        if case .label(let label)? = open.reply, label.isCorrecting, let correction = label.correction {
            try await answer(open, about: correction.change, on: label, with: message, in: turn, in: app)
            return true
        }
        if let change = open.openChange {
            try await answer(open, about: change, with: message, in: turn, in: app)
            return true
        }
        let reviews = open.openReviews
        guard let first = reviews.first else {
            if ReviewAnswer(message.text) != .dismiss { return false }
            await dismiss(open, by: turn, in: app)
            return true
        }
        let pending = reviews.map { $0.pending(isAsked: open.notes?.question != nil) }
        switch try await engine(in: app, { $0.context.reply(to: message, about: pending) }) {
        case .confirm:
            handOver(open, to: turn, withReply: true, addingWords: false)
            guard await first.composer.save(in: app) else { return true }
            first.isSaved = true
            await settle(turn, in: app)
        case .dismiss:
            await dismiss(open, by: turn, in: app)
        case .dropped(let mealID):
            open.drop(mealID)
            guard !open.reviews.isEmpty else {
                await dismiss(open, by: turn, in: app)
                return true
            }
            handOver(open, to: turn, withReply: true)
            await settle(turn, in: app)
        case .changed(let changed, let unused):
            reviews.first { $0.composer.meal.id == changed.meal.id }?.take(changed)
            handOver(open, to: turn, withReply: true)
            // The entry was corrected with the question in sight.
            turn.notes?.question = nil
            turn.unused = unused
        case .unchanged:
            handOver(open, to: turn, withReply: true, addingWords: false)
        case .needsSaving:
            turn.reply = .saveFirst
        case .other(let reply):
            // Another meal or a question about the day stands on its own.
            turn.reply = Self.reply(reply, to: message, draftID: nil)
        }
        return true
    }

    /// Words after a proposed change: "так" saves it, and what else is said goes into it.
    private func answer(
        _ open: Turn, about change: ChangeProposal, on label: LabelReview? = nil, with message: ConversationMessage, in turn: Turn, in app: AppModel
    ) async throws {
        switch try await engine(in: app, focus: change.command.mealID, { $0.context.reply(to: message, about: change) }) {
        case .confirm:
            handOver(open, to: turn, withReply: true, addingWords: false)
            // On a label "так" is the button that is there: it shows the change before anything is stored.
            if label != nil { correct(turn) } else { try await confirm(turn, in: app) }
        case .dismiss:
            await dismiss(open, by: turn, in: app)
        case .unchanged:
            handOver(open, to: turn, withReply: true, addingWords: false)
        case .changed(let changed):
            handOver(open, to: turn, withReply: true)
            if let label {
                label.take(changed)
                turn.unused = changed.unused
            } else {
                turn.reply = .change(changed)
            }
        case .replaced(let reply):
            handOver(open, to: turn)
            turn.reply = Self.reply(reply, to: message, draftID: turn.draftID)
        case .other(let reply):
            // The change still waits for its button.
            turn.reply = Self.reply(reply, to: message, draftID: nil)
        }
    }

    /// Stores the change of a turn, from its button or from "так".
    func confirm(_ turn: Turn, in app: AppModel) async throws {
        guard let change = turn.openChange else { return }
        let command = change.command, operationID = turn.message.operationID
        let preview = try await app.preview { try command.preview(with: $0, operationID: operationID) }
        let receipt = try await app.apply(preview.transaction)
        let changed = preview.meals.first.flatMap { $0.after ?? $0.before }
        await settle(
            turn, tr("operation.\(receipt.operation.action.rawValue)") + ": " + (changed.map(Display.name) ?? ""), operationIDs: [operationID],
            mealID: changed?.id, in: app
        )
        // The label did its job, and its pictures are not needed any more.
        if let draftID = turn.draftID { await app.drafts.discard(draftID, in: app) }
    }

    /// The person said whether food that looks logged already is the same or more of it.
    func answerRepeat(_ componentID: UUID, isMore: Bool, of turn: Turn) {
        guard let change = turn.openChange else { return }
        turn.reply = .change(change.answeringRepeat(componentID, isMore: isMore))
    }

    /// A note sent together with a label, such as "вчора 200 г".
    private func apply(_ words: String, to review: MealReview, of turn: Turn, in app: AppModel) async throws {
        let pending = review.pending(), message = ConversationMessage(text: words)
        guard case .changed(let changed, let unused) = try await engine(in: app, { $0.context.reply(to: message, about: [pending]) }) else {
            turn.unused.append(words)
            return
        }
        review.take(changed)
        turn.unused += unused
    }

    private func dismiss(_ open: Turn, by turn: Turn, in app: AppModel) async {
        await dismiss(open, in: app)
        turn.outcome = Outcome(text: tr("assistant.notSaved"), operationIDs: [])
    }

    /// Runs after a short pause in typing.
    func suggestMode(in app: AppModel) async {
        guard attachments.isEmpty else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count > 3, openTurn == nil else {
            suggestedMode = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        let suggestion = try? await engine(in: app) { $0.suggestedMode(for: ConversationMessage(text: words)) }
        if !Task.isCancelled { suggestedMode = suggestion }
    }

    private func context(in app: AppModel) async throws -> ConversationContext {
        try await engine(in: app) { $0.context }
    }

    private func engine<T: Sendable>(
        in app: AppModel, focus: UUID? = nil, _ body: @escaping @Sendable (ConversationEngine) -> T
    ) async throws -> T {
        let now = app.clock.now, calendar = app.calendar, language = app.preferences.language
        let day = app.selectedDay, focus = focus ?? focusedMealID, zoneID = app.zoneID
        return try await app.load { store in
            body(ConversationEngine(try ConversationContext.load(
                from: store, now: now, calendar: calendar, language: language, selectedDay: day, focusedMealID: focus, zoneID: zoneID
            )))
        }
    }

    private static func reply(
        _ reply: ConversationReply, to message: ConversationMessage, operationID: UUID? = nil, draftID: UUID?
    ) -> Reply {
        switch reply {
        case .entries(let proposals):
            .entries(proposals.enumerated().map { index, proposal in
                MealReview(
                    proposal, operationID: index == 0
                        ? operationID ?? message.operationID : StableID.make("conversation-confirm", message.id.uuidString, String(index)),
                    draftID: draftID
                )
            })
        case .change(let proposal): .change(proposal)
        case .question(let question): .question(question)
        case .needsMenu: .needsMenu
        case .needsPicture: .needsPicture
        case .medicine: .medicine
        case .weight(let kilograms, let instant): .weight(kilograms: kilograms, at: instant)
        case .daySummary(let day): .daySummary(day)
        case .nothing(let reason): .nothing(reason)
        }
    }

    // MARK: Help from outside

    /// The person saw exactly what goes and pressed send.
    func analyse(_ turn: Turn, _ preview: OutboundPreview, in app: AppModel) async {
        guard turn.analysing == nil, turn.outcome == nil else { return }
        let draftID = turn.draftID ?? UUID()
        turn.subject.draftID = draftID
        // What the person wrote in the sheet is about this food as well: "вчора на вечерю".
        let note = preview.request.note ?? ""
        if note != turn.subject.text { turn.subject.words = note.isEmpty ? [] : [note] }
        await keep(turn, in: app)
        turn.analysing = preview.provider.recipient?.organization ?? ""
        turn.analysisProblem = nil
        (turn.subject.other, turn.subject.showsAnswer) = (nil, false)
        await receive(await app.cloud.analyse(preview, for: draftID, in: app), for: turn, in: app)
    }

    private func receive(_ answer: CloudModel.Answer, for turn: Turn, in app: AppModel) async {
        turn.analysing = nil
        // Words that were typed meanwhile may have taken the pictures over to a later line.
        let owner = turns.last { $0.draftID != nil && $0.draftID == turn.draftID } ?? turn
        guard owner.outcome == nil else { return }
        switch answer {
        case .proposals(let proposals, let provenance, let isHeld):
            // Whoever went on without the answer keeps their version, and this one is offered beside it.
            let waits = (isHeld || owner !== turn) && owner.reply?.isReview == true
            guard let (reply, notes) = await reply(to: proposals, provenance, of: owner, isBeside: waits, in: app) else {
                owner.analysisProblem = tr("cloud.failure.nothingFound")
                return
            }
            if waits { return (owner.subject.other, owner.subject.showsAnswer) = ((reply, notes), false) }
            (owner.reply, owner.notes, owner.unused) = (reply, notes, [])
            // The answer knows all of them. Only what is said from now on is about the answer.
            if owner.subject.words.count > 1 { owner.subject.words = [owner.subject.text] }
            await keep(owner, in: app)
        case .obsolete: break
        case .failed(let failure): owner.analysisProblem = CloudText.failure(failure)
        }
    }

    /// Goes on where the conversation was closed: with what was said after the first message, with an answer that came meanwhile,
    /// with one that waits beside the person's own version, or with one that is still on its way. Asking again would cost again.
    private func resume(_ draft: AssistantDraft, _ running: Task<CloudModel.Answer, Never>?, in app: AppModel) async -> Bool {
        let running = draft.status == .analysing ? running : nil, later = draft.content.laterWords
        let accepted = draft.content.proposals.items.isEmpty ? nil : draft.provenance
        guard running != nil || accepted != nil || draft.comparison != nil || !later.isEmpty else { return false }
        let turn = takeMessage()
        turns.append(turn)
        if let accepted, let (reply, notes) = await reply(to: draft.content.proposals, accepted, of: turn, in: app) {
            (turn.reply, turn.notes) = (reply, notes)
        } else {
            turn.reply = (try? await reply(to: await Self.readings(of: turn.pictures), of: turn, in: app)) ?? .plate
        }
        for words in later where ReviewAnswer(words) == nil {
            await ask(Turn(ConversationMessage(text: words), about: Subject(words: [words])), isRead: true, in: app)
        }
        let last = turns.last { $0.draftID == draft.id } ?? turn
        if let held = draft.comparison, let answer = await reply(to: held.proposals, held.provenance, of: last, isBeside: true, in: app) {
            last.subject.other = answer
        }
        if let running {
            last.analysing = app.cloud.provider?.recipient?.organization ?? ""
            await receive(await running.value, for: last, in: app)
        }
        return true
    }

    func cancelAnalysis(of turn: Turn, in app: AppModel) {
        if let draftID = turn.draftID { app.cloud.cancel(draftID) }
    }

    /// Shows the other version of this food, and the one on screen waits in its place. The same button leads back.
    func swapVersions(of turn: Turn) {
        guard let other = turn.subject.other, let reply = turn.reply else { return }
        turn.subject.other = (reply, turn.notes)
        turn.subject.showsAnswer.toggle()
        (turn.reply, turn.notes, turn.unused) = (other.reply, other.notes, [])
    }

    private func reply(
        to proposals: DraftProposals, _ provenance: AnalysisProvenance, of turn: Turn, isBeside: Bool = false, in app: AppModel
    ) async -> (reply: Reply, notes: AnalysisNotes?)? {
        guard let context = try? await context(in: app) else { return nil }
        let mode = turn.message.mode ?? (turn.order == nil ? .log : .menu)
        let meal = app.blankMeal(origin: EntryOrigin(.photo, requestID: turn.draftID ?? turn.id), at: turn.subject.takenAt)
        // The words of all lines: "вчора на обід плов" and later "300 г".
        var message = turn.message
        message.text = turn.subject.text
        switch context.reply(to: proposals, mode: mode, meal: meal, message: message, provenance: provenance) {
        case .food(let reply, let notes):
            // It may stand beside the person's own entry for the same words, and is another one.
            let shown = Self.reply(reply, to: message, operationID: UUID(), draftID: turn.draftID)
            if case .entries(let reviews) = shown {
                let code = turn.subject.scannedBarcode ?? Self.barcode(in: turn.pictures.compactMap(\.reading))
                let own = turn.openReviews.first { $0.composer.isNew && !$0.composer.savesAsPlan }
                for review in reviews {
                    review.offerProducts(barcode: code)
                    // The day on screen is what all the words led to.
                    if let own, review.composer.isNew, !review.composer.savesAsPlan { review.date(like: own.composer.meal, isPlan: false) }
                }
            }
            return (shown, notes)
        case .dishes(let dishes, let notes):
            // What waits beside the order on screen must not change it.
            let order = turn.order.map { isBeside ? OrderReview(copying: $0) : $0 }
                ?? OrderReview([], message: message, draftID: turn.draftID, takenAt: turn.subject.takenAt)
            order.add(dishes)
            order.hearRequest(in: app)
            await order.refresh(in: app)
            return (.order(order), notes)
        case .nothing: return nil
        }
    }

    // MARK: Settling

    /// Called after something was saved. The next message can refer to it.
    func settle(_ turn: Turn, _ text: String, operationIDs: [UUID], mealID: UUID? = nil, in app: AppModel) async {
        turn.outcome = Outcome(text: text, operationIDs: operationIDs)
        // The code went with what was saved, also when an answer from the server used it.
        if scannedBarcode == turn.subject.scannedBarcode { scannedBarcode = nil }
        if let mealID { focusedMealID = mealID }
        await remember(
            .assistant, text, id: Self.lineID(of: turn), draftID: turn.draftID, in: app
        )
    }

    /// Settles a turn once all its entries are saved.
    func settle(_ turn: Turn, in app: AppModel) async {
        let reviews = turn.reviews.filter { !settledReviews.contains($0.id) }
        guard !reviews.isEmpty, reviews.allSatisfy(\.isSaved) else { return }
        settledReviews.formUnion(reviews.map(\.id))
        await settle(
            turn, reviews.map { $0.summary(display: app.display) }.joined(separator: "\n"),
            operationIDs: reviews.compactMap(\.composer.savedOperationID), mealID: reviews.last?.composer.meal.id, in: app
        )
        // Confirming a plan stores no draft along with it, so the pictures go here.
        if reviews.contains(where: { !$0.composer.isNew }), let draftID = turn.draftID { await app.drafts.discard(draftID, in: app) }
        await forgetBadPhotos(before: turn, in: app)
    }

    /// The label that was saved is the better photo of a pack whose first one showed no table, or only its bars.
    private func forgetBadPhotos(before turn: Turn, in app: AppModel) async {
        guard !turn.pictures.isEmpty else { return }
        for earlier in turns.prefix(while: { $0.id != turn.id }) where earlier.outcome == nil {
            let isReplaced = switch earlier.reply {
            case .label(let label): !label.isReadable
            case .unknownBarcode(let code): code == turn.subject.scannedBarcode || turn.reviews.contains { review in
                review.composer.meal.components.contains { $0.food.barcode == code }
            }
            default: false
            }
            guard isReplaced, let draftID = earlier.draftID else { continue }
            (earlier.subject, earlier.reply) = (Subject(), .moved)
            await app.drafts.discard(draftID, in: app)
        }
    }

    /// Takes back everything the turn saved.
    func undo(_ turn: Turn, in app: AppModel) async throws {
        guard let outcome = turn.outcome, !outcome.isUndone else { return }
        for id in outcome.operationIDs.reversed() {
            try await app.undo(id)
            turn.outcome?.remove(id)
            turn.order?.takeBack(id)
        }
        turn.outcome = Outcome(text: outcome.text, operationIDs: [], isUndone: true)
        // Read again tomorrow, the thread must not claim an entry that was taken back.
        let line = Self.lineID(of: turn)
        try? await app.purge(AssistantMessage.self) { $0.id == line }
    }

    private static func lineID(of turn: Turn) -> UUID { StableID.make("conversation-outcome", turn.id.uuidString) }

    /// Nothing of it was wanted. Its pictures go at once.
    func dismiss(_ turn: Turn, in app: AppModel) async {
        turns.removeAll { $0.id == turn.id }
        if let draftID = turn.draftID { await app.drafts.discard(draftID, in: app) }
    }

    /// The thread is kept on the phone for reading back. It never counts as food.
    private func remember(_ role: AssistantMessage.Role, _ text: String, id: UUID, draftID: UUID? = nil, in app: AppModel) async {
        let line = AssistantMessage(id: id, role: role, text: text, draftID: draftID, createdAt: app.clock.now)
        _ = try? await app.update(isUpkeep: true) { store in
            guard try store.find(AssistantMessage.self, id) == nil else { return nil }
            var transaction = DiaryTransaction(action: .saveMessage, isUserVisible: false)
            try transaction.create(line)
            return transaction
        }
    }
}

extension ConversationModel.Turn {
    var reviews: [MealReview] {
        switch reply {
        case .entries(let reviews): reviews
        case .label(let label): [label.entry]
        case .order(let order): order.entries
        default: []
        }
    }

    var order: OrderReview? { if case .order(let order) = reply { order } else { nil } }

    /// What in this turn still waits for a decision.
    var openReviews: [MealReview] { reviews.filter { !$0.isSaved && !$0.composer.meal.components.isEmpty } }
    var openReview: MealReview? { openReviews.first }

    /// Nothing is left of this entry. The others in the same message stay.
    fileprivate func drop(_ mealID: UUID) {
        switch reply {
        case .entries(let reviews): reply = .entries(reviews.filter { $0.composer.meal.id != mealID })
        case .order(let order): order.drop(mealID)
        default: reply = .entries([])
        }
    }
    var openChange: ChangeProposal? { if case .change(let change) = reply, outcome == nil { change } else { nil } }
}

extension ConversationModel.Reply {
    /// Something in it can be saved.
    var isReview: Bool {
        switch self {
        case .entries, .change, .order: true
        case .label(let label): label.isReadable
        default: false
        }
    }
    fileprivate var isMoved: Bool { if case .moved = self { true } else { false } }
}

extension ConversationModel {
    /// Something waits for "Save" that no open draft would bring back.
    var hasUnsavedReview: Bool {
        turns.contains { turn in
            guard turn.outcome == nil, !turn.openReviews.isEmpty || turn.openChange != nil else { return false }
            let isKept = !notKept.contains(turn.id) && turn.draftID.map { id in drafts?.open.contains { $0.id == id } ?? false } ?? false
            return !isKept || turn.openReviews.contains(where: \.isEdited)
        }
    }
}

extension ConversationModel: Hashable {
    nonisolated static func == (lhs: ConversationModel, rhs: ConversationModel) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// One proposed entry while it is reviewed.
@Observable
final class MealReview: Identifiable {
    var isSaved = false
    let composer: MealComposer
    let items: [UUID: ProposedItem]
    /// Food that is in the diary that day already, in the same amount. Worked out again when the amount or the day changes.
    private(set) var repeats: [EntryProposal.PossibleRepeat]
    /// Parts of the plan it confirms that were not seen.
    let leftOut: [MealComponent]
    /// Foods with values from a pack that somebody else read: the server, or volunteers. The person can compare them with
    /// the pack and keep them as products.
    var newProducts: Set<UUID> { Set(readFrom.keys) }
    /// Who read them. Values the person corrected since have another source.
    private(set) var readFrom: [UUID: FoodSource] = [:]
    /// The values were saved for another country.
    fileprivate(set) var otherMarket: String?
    /// The entry as the app and the words made it last. What differs from it was changed by hand.
    private var proposed: MealEntry
    private var hasHandEdits = false
    /// Time of a dish that was kept for later, while it is marked as eaten.
    private var keptTime: MealEntry?
    var id: UUID { composer.id }

    init(meal: MealEntry, isPlan: Bool = false, operationID: UUID, draftID: UUID?) {
        composer = MealComposer(new: meal, asPlan: isPlan, operationID: operationID)
        composer.draftID = draftID
        proposed = meal
        items = [:]
        repeats = []
        leftOut = []
    }

    init(_ proposal: EntryProposal, operationID: UUID, draftID: UUID?) {
        if let plan = proposal.plan {
            // The plan becomes the entry, so the food exists once.
            composer = MealComposer(editing: plan)
            composer.meal = proposal.meal
            composer.savesAsPlan = proposal.isPlan
        } else {
            composer = MealComposer(new: proposal.meal, asPlan: proposal.isPlan, operationID: operationID)
        }
        composer.draftID = draftID
        proposed = proposal.meal
        items = Dictionary(uniqueKeysWithValues: proposal.items.map { ($0.id, $0) })
        repeats = proposal.possibleRepeats
        leftOut = proposal.leftOut
        composer.phrases = Dictionary(uniqueKeysWithValues: proposal.items.map { ($0.id, $0.phrase) })
    }

    /// Offers to save such foods, so that the next pack needs no photo. A code belongs to the pack when there is only one.
    func offerProducts(barcode: String?) {
        let products = composer.meal.components.filter { [.label, .openFoodFacts].contains($0.food.source.kind) }
        if products.count == 1, var product = products.first, product.food.barcode == nil, let barcode {
            var food = product.food
            food.barcode = barcode
            product.setFood(food)
            composer.update(product)
        }
        readFrom = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0.food.source) })
        composer.keptComponents = newProducts
    }

    /// Another food for the same words. It is not the one that was read from the pack.
    func replace(with component: MealComponent) {
        readFrom[component.id] = nil
        composer.replace(with: component)
    }

    /// The entry as the words that follow see it.
    func pending(isAsked: Bool = false) -> PendingReview {
        PendingReview(meal: composer.meal, isPlan: composer.savesAsPlan, isAsked: isAsked)
    }

    func take(_ changed: PendingReview) {
        // "Не гречка, а рис" does not mean that buckwheat is rice from now on.
        for component in changed.meal.components {
            let before = composer.meal.components.first { $0.id == component.id }?.food
            guard let phrase = composer.phrases[component.id], component.food != before, !component.food.isNamed(by: phrase) else { continue }
            composer.phrases[component.id] = nil
        }
        hasHandEdits = isEdited
        composer.meal = changed.meal
        composer.savesAsPlan = changed.isPlan
        proposed = changed.meal
    }

    /// Amounts, foods or the meal were changed by hand, which no draft knows.
    var isEdited: Bool { hasHandEdits || composer.meal != proposed }

    /// The foods of a label were put in.
    func isAsRead() { proposed = composer.meal }

    /// The food belongs to the moment of its picture, or to the day that was said before.
    fileprivate func date(like other: MealEntry, isPlan: Bool) {
        composer.takeTime(of: other)
        composer.savesAsPlan = isPlan
        proposed = composer.meal
    }

    func refreshRepeats(in app: AppModel) async {
        let meal = composer.meal, isPlan = composer.savesAsPlan, now = app.clock.now, calendar = app.calendar, language = app.preferences.language
        guard composer.isNew else { return }
        let found = try? await app.load { store in
            isPlan ? [] : try ConversationContext.load(
                from: store, now: now, calendar: calendar, language: language, selectedDay: calendar.localDate(of: meal.instant)
            ).repeats(in: meal)
        }
        if let found, !Task.isCancelled { repeats = found }
    }

    /// "Уже з'їдено" and "З'їм пізніше". What was eaten lies behind, also when it was to be kept for tomorrow.
    func setEaten(_ isEaten: Bool, in app: AppModel) {
        if isEaten, composer.meal.instant > app.clock.now {
            keptTime = composer.meal
            composer.takeTime(of: app.blankMeal(at: app.clock.now))
        } else if !isEaten, let keptTime {
            composer.takeTime(of: keptTime)
        }
        composer.savesAsPlan = !isEaten
    }

    /// "Записано: Риба в томатному соусі, 260 ккал"
    func summary(display: Display) -> String {
        tr(composer.savesAsPlan ? "operation.planMeal" : "operation.logMeal") + ": " + composer.meal.displayName + ", "
            + display.total(.energy, composer.meal.totals[.energy])
    }
}

extension MealComposer {
    /// Day, meal and moment of another entry.
    fileprivate func takeTime(of other: MealEntry) {
        (meal.slot, meal.instant, meal.timePrecision) = (other.slot, other.instant, other.timePrecision)
    }
}
