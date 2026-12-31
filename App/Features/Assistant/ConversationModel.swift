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
        fileprivate(set) var pictures: [Picture]
        /// Keeps the pictures of this turn until it is settled.
        fileprivate(set) var draftID: UUID?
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
        /// Came after the pictures were changed. Shown only when the person asks for it.
        fileprivate(set) var heldAnswer: Reply?
        fileprivate var heldNotes: AnalysisNotes?
        /// Scanned on its own just before these pictures were taken, so it belongs to the pack in them.
        fileprivate var scannedBarcode: String?
        /// Set when the pictures are older than this conversation. The food belongs to that moment.
        fileprivate var takenAt: Date?
        /// The person saw how the pictures were read and asked for another way.
        fileprivate var isReadingChosen = false
        var id: UUID { message.id }

        fileprivate init(_ message: ConversationMessage, pictures: [Picture] = [], draftID: UUID? = nil) {
            self.message = message
            self.pictures = pictures
            self.draftID = draftID
        }

        /// The same pictures with other words, or read in another way.
        fileprivate convenience init(_ message: ConversationMessage, like other: Turn?) {
            self.init(message, pictures: other?.pictures ?? [], draftID: other?.draftID)
            scannedBarcode = other?.scannedBarcode
            takenAt = other?.takenAt
            isReadingChosen = other?.isReadingChosen ?? false
        }
    }

    struct Outcome: Equatable {
        let text: String
        /// Newest last. Empty when nothing was stored.
        let operationIDs: [UUID]
        var isUndone = false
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

    private func keepDraft(in app: AppModel) async {
        guard !attachments.isEmpty else { return }
        let id = draftID ?? UUID()
        draftID = id
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        await app.drafts.keep(
            id, mode: mode ?? suggestedMode ?? .log, note: note.isEmpty ? nil : note, pictures: attachments.map { ($0.id, $0.data) }, in: app
        )
    }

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
        do {
            guard let content = try await app.drafts.content(of: id, in: app) else {
                problem = tr("draft.gone")
                return
            }
            draftID = id
            text = content.draft.content.note ?? ""
            attachments = content.pictures.compactMap { Picture(id: $0.id, data: $0.data) }
            pictureCount = attachments.map(Self.number).max() ?? 0
            // Shared at lunch and opened in the evening: the food belongs to lunch.
            let created = content.draft.createdAt
            takenAt = app.clock.now.timeIntervalSince(created) > 3600 ? created : nil
            if content.draft.origin != .shared { mode = content.draft.content.mode }
            isOpening = false
            if await !resume(content.draft, in: app) { await suggestFromPictures() }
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
        let message = turn.message
        turn.analysisProblem = nil
        do {
            if let found = try await product(barcode, for: turn, in: app) {
                if !turn.pictures.isEmpty, !message.text.isEmpty { try await apply(message.text, to: found, of: turn, in: app) }
                turn.reply = .entries([found])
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
        scannedBarcode = barcode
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
        var meal = app.blankMeal(origin: EntryOrigin(.label, requestID: draftID ?? message.id), at: turn.takenAt)
        meal.components = [MealComponent(
            id: StableID.make("label-item", message.id.uuidString), food: food,
            portion: usual.map { Portion($0, evidence: QuantityEvidence(.habit), for: food) } ?? .unknown(for: food), link: link,
            assumptions: usual == nil ? [] : [ProposedItem.Assumption.usualAmount.rawValue]
        )]
        return MealReview(meal: meal, operationID: message.operationID, draftID: draftID)
    }

    /// A usual meal instead of a menu. It is still reviewed before it counts.
    func take(_ meal: RepeatableMeal, for turn: Turn, in app: AppModel) {
        let blank = app.blankMeal(slot: MomentParser.parse(turn.message.text, now: app.clock.now, calendar: app.calendar).slot)
        var entry = meal.makeEntry(at: blank.instant, slot: blank.slot, zoneID: blank.zoneID)
        entry.timePrecision = blank.timePrecision
        turn.reply = .entries([MealReview(meal: entry, operationID: turn.message.operationID, draftID: turn.draftID)])
    }

    // MARK: Asking

    func send(in app: AppModel) async {
        guard canSend else { return }
        await ask(takeMessage(), in: app)
    }

    /// Turns what was typed and attached into a line of the conversation, and leaves the field empty for the next one.
    private func takeMessage() -> Turn {
        let turn = Turn(
            ConversationMessage(text: text.trimmingCharacters(in: .whitespacesAndNewlines), mode: mode), pictures: attachments, draftID: draftID
        )
        (turn.scannedBarcode, turn.takenAt) = (scannedBarcode, takenAt)
        text = ""
        attachments = []
        (problem, draftID, mode, suggestedMode, scannedBarcode, takenAt) = (nil, nil, nil, nil, nil, nil)
        return turn
    }

    /// Asks again with an answer to the question, in place of the question.
    func answer(_ option: ConversationQuestion.Option, in app: AppModel) async {
        let turn = turns.first { $0.id == option.message.id }
        turns.removeAll { $0.id == option.message.id }
        await ask(Turn(option.message, like: turn), in: app)
    }

    /// The same words and pictures, read the way the person says.
    func ask(_ turn: Turn, as mode: AssistantMode?, in app: AppModel) async {
        turns.removeAll { $0.id == turn.id }
        var changed = turn.message
        changed.mode = mode
        let next = Turn(changed, like: turn)
        next.isReadingChosen = true
        await ask(next, in: app)
    }

    /// Once more after something went wrong.
    func retry(_ turn: Turn, in app: AppModel) async {
        turns.removeAll { $0.id == turn.id }
        await ask(Turn(turn.message, like: turn), in: app)
    }

    /// A picture of a sent message was turned or cropped, so it is read once more. A saved turn stays as it is.
    func reread(_ turn: Turn, in app: AppModel) async {
        guard turn.outcome == nil, let draftID = turn.draftID else { return }
        await app.drafts.keep(
            draftID, mode: turn.message.mode ?? .log, note: turn.message.text.isEmpty ? nil : turn.message.text,
            pictures: turn.pictures.map { ($0.id, $0.data) }, in: app
        )
        turn.reply = nil
        turn.unused = []
        do {
            turn.reply = try await reply(to: await Self.readings(of: turn.pictures), of: turn, in: app)
        } catch {
            turn.reply = .failed(UserMessage.text(for: error))
        }
    }

    private func ask(_ turn: Turn, in app: AppModel) async {
        var message = turn.message
        let pictures = turn.pictures, open = pictures.isEmpty ? openTurn : nil
        turns.append(turn)
        await remember(
            .person, [pictures.isEmpty ? nil : tr("picture.count", pictures.count), message.text.isEmpty ? nil : message.text]
                .compactMap(\.self).joined(separator: ". "),
            id: message.id, draftID: turn.draftID, in: app
        )
        if pictures.isEmpty, let asked = turns.last(where: { $0.id != turn.id }), case .question(let question) = asked.reply,
           let answered = question.answered(by: message.text, now: app.clock.now, calendar: app.calendar) {
            // An answer that was typed instead of tapped.
            message = answered
            takeOver(asked, by: turn)
        }
        do {
            if !pictures.isEmpty {
                turn.reply = try await reply(to: await Self.readings(of: turn.pictures), of: turn, in: app)
            } else if let pasted = Self.pasted(message) {
                // The words are the menu itself, so they are no note about it.
                turn.reply = try await reply(to: pasted, of: turn, note: "", in: app)
            } else if let open, message.mode == nil || message.mode == .correction, try await answer(open, with: message, in: turn, in: app) {
                return
            } else {
                turn.reply = try await reply(to: message, in: turn, in: app)
            }
        } catch {
            turn.reply = .failed(UserMessage.text(for: error))
        }
    }

    private func reply(to message: ConversationMessage, in turn: Turn, in app: AppModel) async throws -> Reply {
        // A plate photo was shown before, and these are the words for it.
        if let plate = turns.last(where: { $0.id != turn.id }), case .plate = plate.reply { takeOver(plate, by: turn) }
        let reply = try await engine(in: app) { $0.reply(to: message) }
        if let order = lastOrder(naming: message.text, in: app), order.hear(message.text, in: app) {
            // A refused dish that is planned already leaves the diary. Another one is taken from the menu, with its size.
            if case .change = reply {} else { return .order(order) }
        }
        let shown = Self.reply(reply, to: message, draftID: turn.draftID)
        date(shown, like: turn, words: message.text, in: app)
        return shown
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

    private func takeOver(_ earlier: Turn, by turn: Turn) {
        turn.pictures = earlier.pictures
        turn.draftID = earlier.draftID
        turn.takenAt = earlier.takenAt
        earlier.reply = .moved
        earlier.pictures = []
    }

    /// Words for an older picture, such as one that was shared at lunch. Unless they name a day or a meal themselves,
    /// the food belongs to the moment of the picture.
    private func date(_ reply: Reply, like turn: Turn, words: String, in app: AppModel) {
        guard let takenAt = turn.takenAt, case .entries(let reviews) = reply else { return }
        let said = MomentParser.parse(words, now: app.clock.now, calendar: app.calendar), blank = app.blankMeal(at: takenAt)
        guard said.day == nil, said.time == nil, said.slot == nil, said.dayPart == nil else { return }
        for review in reviews where review.composer.isNew {
            review.composer.meal.slot = blank.slot
            (review.composer.meal.instant, review.composer.meal.timePrecision) = (blank.instant, blank.timePrecision)
        }
    }

    private func reply(to images: [RecognizedImage], of turn: Turn, note: String? = nil, in app: AppModel) async throws -> Reply {
        var message = turn.message
        if let note { message.text = note }
        // "Записати їжу" and "Виправити запис" say what the pictures are for. How to read them is up to what they show,
        // until the person has seen the result and says it differently.
        let isPurpose = !turn.isReadingChosen && (message.mode == .log || message.mode == .correction)
        switch (isPurpose ? nil : message.mode) ?? Self.suggestedMode(for: images) {
        case .menu:
            let order = OrderReview(images, message: message, draftID: turn.draftID)
            order.hearRequest(in: app)
            await order.refresh(in: app)
            return .order(order)
        case .label:
            let review = LabelReview(
                images, meal: app.blankMeal(origin: EntryOrigin(.label, requestID: turn.draftID ?? message.id), at: turn.takenAt),
                message: message, draftID: turn.draftID, today: app.today, market: app.preferences.market,
                scannedBarcode: turn.scannedBarcode
            )
            // A supplement leads to Pills, and so does a box of medicine. Neither has a nutrition table to ask for, and the
            // code on it is nobody's business but the person's.
            if review.isSupplement {
                turn.unused = message.text.isEmpty ? [] : [message.text]
                return .label(review)
            }
            if !review.isReadable, SupplementLabel.showsPills(images) { return .medicine }
            // A photo of the bars alone is enough for a product somebody knows.
            if !review.isReadable, let barcode = Self.barcode(in: images) {
                await find(barcode, for: turn, in: app)
                if let reply = turn.reply { return reply }
            }
            await findEarlierEntries(for: review, in: app)
            if review.hasComposition, !message.text.isEmpty { try await apply(message.text, to: review.entry, of: turn, in: app) }
            return .label(review)
        case .log, .correction:
            guard !message.text.isEmpty else { return .plate }
            var plain = message
            if plain.mode == .log { plain.mode = nil }
            let reply = Self.reply(try await engine(in: app) { [plain] in $0.reply(to: plain) }, to: message, draftID: turn.draftID)
            date(reply, like: turn, words: message.text, in: app)
            return reply
        }
    }

    /// The one code in the pictures. With two of them nobody knows which pack is meant.
    private static func barcode(in images: [RecognizedImage]) -> String? {
        let codes = Set(images.flatMap(\.barcodes).compactMap { PackageBarcode.normalized($0.payload) })
        return codes.count == 1 ? codes.first : nil
    }

    private func findEarlierEntries(for review: LabelReview, in app: AppModel) async {
        guard review.isOneProduct, let food = review.products.first?.food else { return }
        review.earlier = (try? await context(in: app).entries(like: food)) ?? []
    }

    /// Puts the values of a label into an entry that was logged before.
    func correct(_ entry: ConversationContext.EarlierEntry, with component: MealComponent, from turn: Turn, in app: AppModel) async {
        turn.reply = .change(ChangeProposal(command: .replaceComponent(
            meal: RecordVersion(id: entry.meal.id, revision: entry.meal.revision), component
        )))
    }

    // MARK: Words about a review on screen

    /// The newest review or change that nobody confirmed yet. Words that follow are about it first.
    private var openTurn: Turn? {
        turns.last { $0.outcome == nil && ($0.openReview != nil || $0.order != nil || $0.openChange != nil) }
    }

    /// True when the words were about the review and it was changed, confirmed or dropped.
    private func answer(_ open: Turn, with message: ConversationMessage, in turn: Turn, in app: AppModel) async throws -> Bool {
        if let order = open.order, order.hear(message.text, in: app) {
            move(open, to: turn)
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
            move(open, to: turn)
            guard await first.composer.save(in: app) else { return true }
            first.isSaved = true
            await settle(turn, in: app)
        case .dismiss:
            await dismiss(open, by: turn, in: app)
        case .changed(let changed, let unused):
            reviews.first { $0.composer.meal.id == changed.meal.id }?.take(changed)
            move(open, to: turn)
            // The entry was corrected with the question in sight.
            turn.notes?.question = nil
            turn.unused = unused
        case .unchanged:
            move(open, to: turn)
        case .needsSaving:
            turn.reply = .saveFirst
        case .other(let reply):
            // Another meal or a question about the day stands on its own.
            turn.reply = Self.reply(reply, to: message, draftID: nil)
        }
        return true
    }

    /// Words after a proposed change: "так" saves it, and a new amount replaces it.
    private func answer(
        _ open: Turn, about change: ChangeProposal, with message: ConversationMessage, in turn: Turn, in app: AppModel
    ) async throws {
        if let answered = change.answeringRepeat(with: message.text) {
            move(open, to: turn)
            turn.reply = .change(answered)
            return
        }
        switch ReviewAnswer(message.text) {
        case .confirm:
            move(open, to: turn)
            // Whether the bread is the same as before has to be said first.
            if change.possibleRepeats.isEmpty { try? await confirm(turn, in: app) }
        case .dismiss:
            await dismiss(open, by: turn, in: app)
        case nil:
            let reply = try await engine(in: app, focus: change.command.mealID) { $0.reply(to: message) }
            // What was proposed before is out of date once the same entry changes in another way.
            if case .change(let new) = reply, new.command.mealID == change.command.mealID { open.reply = .moved }
            turn.reply = Self.reply(reply, to: message, draftID: turn.draftID)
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
            turn, tr("operation.\(receipt.operation.action.rawValue)") + ": " + (changed?.displayName ?? ""), operationIDs: [operationID],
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
            turn.unused = [words]
            return
        }
        review.take(changed)
        turn.unused = unused
    }

    private func move(_ old: Turn, to new: Turn) {
        new.reply = old.reply
        new.pictures = old.pictures
        new.draftID = old.draftID
        (new.scannedBarcode, new.takenAt) = (old.scannedBarcode, old.takenAt)
        new.notes = old.notes
        old.reply = .moved
        old.pictures = []
        old.notes = nil
        old.unused = []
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
        let day = app.selectedDay, focus = focus ?? focusedMealID
        return try await app.load { store in
            body(ConversationEngine(try ConversationContext.load(
                from: store, now: now, calendar: calendar, language: language, selectedDay: day, focusedMealID: focus
            )))
        }
    }

    private static func reply(_ reply: ConversationReply, to message: ConversationMessage, draftID: UUID?) -> Reply {
        switch reply {
        case .entries(let proposals):
            .entries(proposals.enumerated().map { index, proposal in
                MealReview(
                    proposal, operationID: index == 0
                        ? message.operationID : StableID.make("conversation-confirm", message.id.uuidString, String(index)),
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
        if turn.draftID == nil {
            turn.draftID = draftID
            await app.drafts.keep(draftID, mode: preview.request.mode, note: preview.request.note, pictures: [], in: app)
        }
        turn.analysing = preview.provider.recipient?.organization ?? ""
        turn.analysisProblem = nil
        turn.heldAnswer = nil
        await receive(await app.cloud.analyse(preview, for: draftID, in: app), for: turn, in: app)
    }

    private func receive(_ answer: CloudModel.Answer, for turn: Turn, in app: AppModel) async {
        turn.analysing = nil
        // Words that were typed meanwhile may have taken the pictures over to a later line.
        let owner = turns.last { $0.draftID != nil && $0.draftID == turn.draftID } ?? turn
        guard owner.outcome == nil else { return }
        switch answer {
        case .proposals(let proposals, let provenance, let isHeld):
            guard let (reply, notes) = await reply(to: proposals, provenance, of: owner, in: app) else {
                owner.analysisProblem = tr("cloud.failure.nothingFound")
                return
            }
            // Whoever went on without the answer keeps their version, and this one is offered beside it.
            if isHeld || owner !== turn { (owner.heldAnswer, owner.heldNotes) = (reply, notes) } else { (owner.reply, owner.notes) = (reply, notes) }
        case .obsolete: break
        case .failed(let failure): owner.analysisProblem = CloudText.failure(failure)
        }
    }

    /// Goes on where the conversation was closed: with an answer that came meanwhile, with one that waits beside the
    /// person's own version, or with one that is still on its way. Asking again would cost again.
    private func resume(_ draft: AssistantDraft, in app: AppModel) async -> Bool {
        let isRunning = app.cloud.running[draft.id] != nil
        let accepted = draft.content.proposals.items.isEmpty ? nil : draft.provenance
        guard isRunning || accepted != nil || draft.comparison != nil else { return false }
        let turn = takeMessage()
        turns.append(turn)
        if let accepted, let (reply, notes) = await reply(to: draft.content.proposals, accepted, of: turn, in: app) {
            (turn.reply, turn.notes) = (reply, notes)
        } else {
            turn.reply = (try? await reply(to: await Self.readings(of: turn.pictures), of: turn, in: app)) ?? .plate
        }
        if let held = draft.comparison, let (reply, notes) = await reply(to: held.proposals, held.provenance, of: turn, in: app) {
            (turn.heldAnswer, turn.heldNotes) = (reply, notes)
        }
        if isRunning {
            turn.analysing = app.cloud.provider?.recipient?.organization ?? ""
            if let answer = await app.cloud.running[draft.id]?.value { await receive(answer, for: turn, in: app) }
            turn.analysing = nil
        }
        return true
    }

    func cancelAnalysis(of turn: Turn, in app: AppModel) {
        if let draftID = turn.draftID { app.cloud.cancel(draftID) }
    }

    func useHeldAnswer(of turn: Turn) {
        guard let answer = turn.heldAnswer else { return }
        (turn.reply, turn.notes) = (answer, turn.heldNotes)
        (turn.heldAnswer, turn.heldNotes) = (nil, nil)
    }

    private func reply(
        to proposals: DraftProposals, _ provenance: AnalysisProvenance, of turn: Turn, in app: AppModel
    ) async -> (reply: Reply, notes: AnalysisNotes)? {
        guard let context = try? await context(in: app) else { return nil }
        let mode = turn.message.mode ?? (turn.order == nil ? .log : .menu)
        let meal = app.blankMeal(origin: EntryOrigin(.photo, requestID: turn.draftID ?? turn.id), at: turn.takenAt)
        switch context.reply(to: proposals, mode: mode, meal: meal, message: turn.message, provenance: provenance) {
        case .food(let reply, let notes):
            let shown = Self.reply(reply, to: turn.message, draftID: turn.draftID)
            if case .entries(let reviews) = shown {
                let code = turn.scannedBarcode ?? Self.barcode(in: turn.pictures.compactMap(\.reading))
                for review in reviews { review.offerProducts(barcode: code) }
            }
            return (shown, notes)
        case .dishes(let dishes, let notes):
            let order = turn.order ?? OrderReview([], message: turn.message, draftID: turn.draftID)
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
        if let mealID { focusedMealID = mealID }
        await remember(
            .assistant, text, id: StableID.make("conversation-outcome", turn.id.uuidString), draftID: turn.draftID, in: app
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
    }

    /// Takes back everything the turn saved.
    func undo(_ turn: Turn, in app: AppModel) async throws {
        guard let outcome = turn.outcome, !outcome.isUndone else { return }
        for id in outcome.operationIDs.reversed() { try await app.undo(id) }
        turn.outcome?.isUndone = true
    }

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
    var openChange: ChangeProposal? { if case .change(let change) = reply, outcome == nil { change } else { nil } }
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
    let repeats: [EntryProposal.PossibleRepeat]
    /// Parts of the plan it confirms that were not seen.
    let leftOut: [MealComponent]
    /// Foods with values from a pack that somebody else read: the server, or volunteers. The person can compare them with
    /// the pack and keep them as products.
    private(set) var newProducts: Set<UUID> = []
    /// The values were saved for another country.
    fileprivate(set) var otherMarket: String?
    var id: UUID { composer.id }

    init(meal: MealEntry, operationID: UUID, draftID: UUID?) {
        composer = MealComposer(new: meal, operationID: operationID)
        composer.draftID = draftID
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
        newProducts = Set(products.map(\.id))
        composer.keptComponents = newProducts
    }

    /// The entry as the words that follow see it.
    func pending(isAsked: Bool = false) -> PendingReview {
        PendingReview(meal: composer.meal, isPlan: composer.savesAsPlan, isAsked: isAsked)
    }

    func take(_ changed: PendingReview) {
        composer.meal = changed.meal
        composer.savesAsPlan = changed.isPlan
    }

    /// "Записано: Риба в томатному соусі, 260 ккал"
    func summary(display: Display) -> String {
        tr(composer.savesAsPlan ? "operation.planMeal" : "operation.logMeal") + ": " + composer.meal.displayName + ", "
            + display.total(.energy, composer.meal.totals[.energy])
    }
}
