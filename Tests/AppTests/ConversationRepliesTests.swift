import Foundation
import Testing
import TrackerDomain
import TrackerInbox
import UIKit
@testable import Tracker

/// Conversations in the app itself: what is on screen after each message, and what the diary holds in the end. The rules for
/// single sentences are tested in the package, see `ChatTests`.
@MainActor
@Suite(.serialized) struct ConversationRepliesTests {
    private struct Clock: TimeSource { let now: Date }

    private let kyiv = ReportingCalendar(zoneID: "Europe/Kyiv")

    private func instant(_ time: String, on day: String = "2026-12-21") -> Date {
        kyiv.instant(on: LocalDate(iso: day)!, at: LocalTime(text: time)!)
    }

    private func day(_ meal: MealEntry) -> String { kyiv.localDate(of: meal.instant).iso }

    private func open(_ time: String, on day: String = "2026-12-21", store: URL? = nil) async -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: store ?? .temporaryDirectory.appending(path: "app-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.clock = Clock(now: instant(time, on: day))
        configuration.usesFakeServices = true
        let app = AppModel(configuration: configuration)
        await app.open()
        return app
    }

    private func say(_ texts: String..., to model: ConversationModel, in app: AppModel) async {
        for text in texts {
            model.text = text
            await model.send(in: app)
        }
    }

    private func diary(_ app: AppModel) async throws -> [MealEntry] {
        try await app.load { try $0.fetch(MealEntry.self).map(\.value) }.filter { $0.state != .voided }.sorted { $0.instant < $1.instant }
    }

    private func eaten(_ app: AppModel) async throws -> Rational {
        try await diary(app).filter { $0.state == .consumed }.compactMap { $0.totals[.energy].knownValue }.reduce(0) { $0 + $1 }
    }

    private func food(_ slug: String, _ grams: Rational) -> MealComponent {
        MealComponent(food: ReferenceFoods[slug]!.snapshot(named: .ukrainian), quantity: EnteredQuantity(grams, .gram))
    }

    private func log(_ foods: [MealComponent], at time: String, _ slot: MealSlot, as state: MealState, in app: AppModel) async throws {
        let meal = MealEntry(slot: slot, state: .proposed, instant: instant(time), zoneID: kyiv.zoneID, components: foods)
        _ = try await app.perform { try $0.add(meal, as: state) }
    }

    // MARK: "Так" and "ні" after a proposed change

    @Test func agreementSavesTheChangeOnScreenOnce() async throws {
        let app = await open("20:00"), model = ConversationModel()
        await say("рис 200 г", "так", "рису було 100 г", to: model, in: app)
        #expect(model.turns.last?.openChange != nil)
        #expect(try await eaten(app) == 260, "Nothing is stored before the person agrees")
        await say("так", to: model, in: app)
        #expect(model.turns.last?.outcome != nil)
        #expect(try await eaten(app) == 130)
        await say("так", to: model, in: app)
        #expect(try await diary(app).count == 1)
        #expect(try await eaten(app) == 130)
    }

    @Test func refusalLeavesTheDiaryAsItWas() async throws {
        let app = await open("20:00"), model = ConversationModel()
        await say("рис 200 г", "так", "рису було 100 г", "ні", to: model, in: app)
        #expect(try await eaten(app) == 260)
        await say("так", to: model, in: app)
        #expect(try await eaten(app) == 260, "The refused change does not come back")
    }

    /// Another amount replaces what was proposed before, and the old proposal can no longer be saved.
    @Test func aSecondCorrectionReplacesTheFirst() async throws {
        let app = await open("20:00"), model = ConversationModel()
        await say("рис 200 г", "так", "рису було 100 г", "ні, 150 г", to: model, in: app)
        #expect(model.turns.filter { $0.openChange != nil }.count == 1)
        await say("так", to: model, in: app)
        #expect(try await eaten(app) == 195)
    }

    // MARK: Questions

    @Test func aTypedAnswerCountsLikeATap() async throws {
        let app = await open("20:00"), model = ConversationModel()
        await say("випив протеїн 40 г", to: model, in: app)
        guard case .question? = model.turns.last?.reply else {
            Issue.record("No question about the liquid")
            return
        }
        await say("з молоком 300 мл", to: model, in: app)
        let meal = try #require(model.turns.last?.reviews.first?.composer.meal)
        #expect(meal.components.count == 2 && meal.components[1].portion.entered.value == 300)
        let open = model.turns.contains { turn in
            guard case .question? = turn.reply else { return false }
            return true
        }
        #expect(!open, "The question is answered")
    }

    /// Bread was eaten at lunch, the salmon is planned.
    @Test func theSameBreadIsCountedOnlyWhenThePersonSaysSo() async throws {
        let app = await open("19:30"), model = ConversationModel()
        try await log([food("bread_rye", 60)], at: "13:00", .lunch, as: .consumed, in: app)
        try await log([food("salmon_atlantic_farmed_cooked", 170)], at: "19:00", .dinner, as: .planned, in: app)
        let before = try await eaten(app)
        await say("з'їв лосось і житній хліб 60 г", to: model, in: app)
        #expect(model.turns.last?.openChange?.possibleRepeats.count == 1)
        await say("так", to: model, in: app)
        #expect(model.turns.last?.openChange?.possibleRepeats.isEmpty == true, "\"Is it the same food?\" \"Yes.\"")
        #expect(try await eaten(app) == before)
        await say("так", to: model, in: app)
        let meals = try await diary(app)
        #expect(meals.map(\.state) == [.consumed, .consumed], "\(String(describing: model.turns.last?.reply))")
        #expect(meals.flatMap(\.components).count == 2)
    }

    // MARK: Orders

    /// "Подвійну курку відмовили. Порахуй тільки скляну курку", after the order was planned already.
    @Test func anOrderListensAfterItsDishesWereSaved() async throws {
        let app = await open("13:00"), model = ConversationModel(mode: .menu)
        await say("Скляна курка 350 г 239 ₴\nПодвійна курка 420 г 345 ₴\nРис з овочами 200 г 89 ₴", to: model, in: app)
        await say("замовив подвійну курку", to: model, in: app)
        let turn = try #require(model.turns.last { $0.order != nil }), review = try #require(turn.order?.entries.first)
        #expect(await review.composer.save(in: app))
        review.isSaved = true
        await model.settle(turn, in: app)
        #expect(try await diary(app).count == 1)

        await say("Подвійну курку відмовили", to: model, in: app)
        #expect(model.turns.last?.openChange != nil, "\(String(describing: model.turns.last?.reply))")
        await say("так", to: model, in: app)
        #expect(try await diary(app).isEmpty)

        await say("Порахуй як обід тільки скляну курку, всю порцію", to: model, in: app)
        let glass = try #require(model.turns.last?.openReview?.composer.meal)
        #expect(glass.displayName.contains("Скляна курка") && !glass.displayName.contains("Подвійна"))
    }

    // MARK: Answers of a cloud analysis

    private func answered(_ foods: [(name: String, grams: Rational)], question: String? = nil, in app: AppModel) async throws -> ConversationModel {
        let items = foods.map { name, grams in
            let id = UUID(), food = FoodSnapshot(name: name, nutrients: NutrientVector()), evidence = QuantityEvidence(.visualEstimate)
            return DraftProposal(
                id: id, intent: .eaten, food: food, component: MealComponent(id: id, food: food, portion: .unknown(for: food)),
                offer: .init(quantity: EnteredQuantity(grams, .gram, low: grams - 40, high: grams + 40), meaning: .served, evidence: evidence),
                evidence: [.init(inputID: "img-1", text: name.lowercased())]
            )
        }
        let provenance = AnalysisProvenance(requestID: UUID(), provider: .openAIResponses, model: "vision-test")
        var draft = AssistantDraft(
            origin: .photo, content: .init(mode: .log, assets: [try #require(DraftAsset(id: "img-1", fileName: "img-1.jpg"))]), createdAt: app.clock.now
        )
        try draft.startAnalysis(provenance)
        #expect(draft.receive(DraftProposals(items: items, assistantQuestion: question), for: provenance.requestID) == .accepted)
        #expect(await app.drafts.keep(draft, pictures: [("img-1", DebugPictures.plate)], in: app))
        let model = ConversationModel()
        await model.open(draft: draft.id, in: app)
        return model
    }

    /// The person paid for the amounts the model saw. One word is enough to use them.
    @Test func whatTheModelSawIsAnsweredWithOneWord() async throws {
        let app = await open("20:00"), model = try await answered([("Рис", 150), ("Лосось", 180)], in: app)
        let seen = try #require(model.turns.last?.reviews.first?.composer.meal)
        #expect(seen.components.map { $0.portion.offer?.value } == [150, 180])
        #expect(seen.totals[.energy].knownValue == nil)
        await say("усе", to: model, in: app)
        let review = try #require(model.turns.last?.openReview)
        #expect(review.composer.meal.components.map { $0.portion.resolved?.amount } == [150, 180])
        await say("так", to: model, in: app)
        #expect(try await diary(app).map(\.state) == [.consumed])
        #expect(try await app.load { try $0.fetch(AssistantDraft.self).filter { $0.value.isOpen } }.isEmpty, "Its pictures are not needed any more")
    }

    /// The plan becomes the entry, whether the person typed or photographed it.
    @Test func aPhotoOfThePlannedDinnerLeavesOneEntry() async throws {
        let app = await open("19:30")
        try await log([food("salmon_atlantic_farmed_cooked", 170)], at: "19:00", .dinner, as: .planned, in: app)
        let model = try await answered([("Лосось", 180)], in: app)
        #expect(model.turns.last?.reviews.first?.composer.original != nil)
        await say("так", to: model, in: app)
        let meals = try await diary(app)
        #expect(meals.map(\.state) == [.consumed] && meals[0].components[0].portion.resolved?.amount == 170)
        #expect(try await app.load { try $0.fetch(AssistantDraft.self).filter { $0.value.isOpen } }.isEmpty)
    }

    // MARK: Nothing said is forgotten

    private func label(_ model: ConversationModel) throws -> LabelReview {
        guard case .label(let review)? = model.turns.last?.reply else { throw Missing(what: "a label, got \(String(describing: model.turns.last?.reply))") }
        return review
    }

    private struct Missing: Error { let what: String }

    /// The photo is there first, the words come after it. Closing the sheet loses neither.
    @Test func wordsAfterThePhotoAreInTheDraft() async throws {
        let app = await open("14:00"), model = ConversationModel()
        await model.attach(DebugPictures.label, in: app)
        await say("вчора 200 г", to: model, in: app)
        #expect(!model.hasUnsavedReview, "The draft holds all of it")

        let again = ConversationModel()
        await again.open(draft: try #require(app.drafts.open.first?.id), in: app)
        #expect(again.text == "вчора 200 г")
        await again.send(in: app)
        let meal = try label(again).entry.composer.meal
        #expect(day(meal) == "2026-12-20" && meal.totals[.energy].knownValue == 260)
    }

    /// Later lines are gone through again, and none of them saves anything.
    @Test func aReopenedDraftGoesOnWithTheLastWords() async throws {
        let app = await open("14:00"), model = ConversationModel()
        await model.attach(DebugPictures.label, in: app)
        await say("200 г", "точно?", "ні, 150 г", to: model, in: app)
        let again = ConversationModel()
        await again.open(draft: try #require(app.drafts.open.first?.id), in: app)
        #expect(try label(again).entry.composer.meal.components.map { $0.portion.resolved?.amount } == [150])
        #expect(try await diary(app).isEmpty)
    }

    /// "Вчора на обід" with a plate nobody could read, and then what was on it.
    @Test func wordsAfterAnUnreadPhotoBelongToIt() async throws {
        let app = await open("13:00"), model = ConversationModel()
        await model.attach([DebugPictures.plate], in: app)
        await say("вчора на обід", "дякую", "200 г курки", to: model, in: app)
        let review = try #require(model.turns.last?.openReview)
        #expect(review.composer.draftID == app.drafts.open.first?.id && review.composer.draftID != nil)
        #expect(day(review.composer.meal) == "2026-12-20" && review.composer.meal.slot == .lunch)
        await say("так", to: model, in: app)
        #expect(try await diary(app).count == 1)
        await app.drafts.diaryChanged(in: app)
        #expect(app.drafts.open.isEmpty)
    }

    /// The page of the day before was open when the photo was added.
    @Test func aDraftKnowsItsDay() async throws {
        let first = await open("10:00", on: "2026-12-22"), model = ConversationModel()
        first.selectedDay = LocalDate(iso: "2026-12-21")!
        await model.attach([DebugPictures.plate], in: first)
        let later = await open("12:30", on: "2026-12-22", store: first.diaryDirectory), again = ConversationModel()
        await again.open(draft: try #require(later.drafts.open.first?.id), in: later)
        await say("гречка 200 г", to: again, in: later)
        #expect(try day(#require(again.turns.last?.openReview).composer.meal) == "2026-12-21")
    }

    @Test func anOldPhotoTakesItsDayAlong() async throws {
        let first = await open("13:00"), model = ConversationModel()
        await model.attach([DebugPictures.plate], in: first)
        let later = await open("09:00", on: "2026-12-22", store: first.diaryDirectory), again = ConversationModel()
        await again.open(draft: try #require(later.drafts.open.first?.id), in: later)
        await again.detach(try #require(again.attachments.first), in: later)
        await say("кава 200 мл", to: again, in: later)
        let meal = try #require(again.turns.last?.openReview).composer.meal
        #expect(day(meal) == "2026-12-22" && meal.slot == .breakfast)
    }

    @Test func closingAsksWhileSomethingWaits() async throws {
        let app = await open("14:00"), model = ConversationModel()
        await say("гречка 200 г", "скільки калорій лишилось?", to: model, in: app)
        #expect(model.hasUnsavedReview)
        await say("так", to: model, in: app)
        #expect(!model.hasUnsavedReview)
    }

    /// One of two meals was not eaten after all.
    @Test func takingOneMealBackKeepsTheOther() async throws {
        let app = await open("20:30"), model = ConversationModel()
        await say("на обід борщ 300 г, на вечерю сібас 180 г", "сібас не їв", to: model, in: app)
        #expect(model.turns.last?.openReviews.map(\.composer.meal.slot) == [.lunch] && model.turns.last?.outcome == nil)
    }

    @Test func twoSkippedMealsBothWait() async throws {
        let app = await open("21:00"), model = ConversationModel()
        await say("обід пропустив", "і вечерю пропустив", to: model, in: app)
        #expect(model.turns.filter { $0.openChange != nil }.count == 2)
        await say("так", "так", to: model, in: app)
        #expect(try await diary(app).map(\.slot) == [.lunch, .dinner])
    }

    /// The sea bass was planned, the apple was changed since. What can be taken back is, once.
    @Test func undoGoesOnWhereItStopped() async throws {
        let app = await open("14:00"), model = ConversationModel()
        await say("з'їв яблуко 150 г, на вечерю буде сібас 180 г", "так", "так", to: model, in: app)
        let saved = try #require(model.turns.last)
        #expect(saved.outcome?.operationIDs.count == 2)
        await say("яблуко було 200 г", "так", to: model, in: app)
        await #expect(throws: (any Error).self) { try await model.undo(saved, in: app) }
        #expect(saved.outcome?.operationIDs.count == 1 && saved.outcome?.isUndone == false)
        #expect(try await diary(app).map(\.state) == [.consumed])
    }

    /// "Не гречка, а рис" is about one meal and not about the word.
    @Test func aReplacedFoodTeachesNothing() async throws {
        let app = await open("14:00"), model = ConversationModel()
        await say("гречка 200 г", "не гречка, а рис", "так", to: model, in: app)
        #expect(try await diary(app).first?.displayName.hasPrefix("Рис") == true)
        #expect(try await app.load { try $0.fetch(FoodHabit.self).map(\.value) }.allSatisfy { !$0.food.name.hasPrefix("Рис") })
    }

    @Test func aRepeatIsNoticedOnceTheAmountIsKnown() async throws {
        let app = await open("15:00"), model = ConversationModel()
        try await log([food("rice_white_cooked", 300)], at: "13:00", .lunch, as: .consumed, in: app)
        await say("рис", "300 г", to: model, in: app)
        let review = try #require(model.turns.last?.openReview)
        await review.refreshRepeats(in: app)
        #expect(review.repeats.count == 1)
    }

    // MARK: Labels

    @Test func namingAProductKeepsTheOtherFood() async throws {
        let app = await open("14:00"), model = ConversationModel()
        await model.attach(DebugPictures.label, in: app)
        await say("200 г, і хліб 40 г", to: model, in: app)
        let review = try label(model), composer = review.entry.composer
        #expect(composer.meal.components.map { $0.portion.resolved?.amount } == [200, 40])
        review.products[0].name = "Йогурт"
        review.update()
        review.keepsProducts = false
        #expect(composer.meal.components.map { $0.portion.resolved?.amount } == [200, 40])
        #expect(composer.meal.components[0].food.name == "Йогурт")

        // What the person put in by hand or took out stays that way.
        var other = composer.meal.components[1]
        other.setFood(ReferenceFoods["gouda"]!.snapshot(named: .ukrainian))
        composer.update(other)
        composer.remove(composer.meal.components[0].id)
        review.products[0].name = "Йогурт білий"
        review.update()
        #expect(composer.meal.components.map(\.food.name) == [other.food.name])
    }

    @Test func confirmingOnePackKeepsWhatWasChecked() async throws {
        let app = await open("14:00"), model = ConversationModel()
        await model.attach(DebugPictures.label, in: app)
        await say("200 г", to: model, in: app)
        let review = try label(model)
        var form = try #require(review.products.first?.form)
        (form.energy, form.name) = (520, "Моя риба")
        review.products[0].use(form)
        review.update()
        review.regroup(asOne: true)
        #expect(review.products.map(\.name) == ["Моя риба"] && review.entry.composer.meal.totals[.energy].knownValue == 1040)
        #expect(model.hasUnsavedReview, "Checked values are in no draft")
    }

    /// Yesterday's fish has other values and another amount. The label and the words correct that entry, and nothing new is logged.
    @Test func aLabelCorrectsTheEntryThatIsThere() async throws {
        let app = await open("14:00"), fish = FoodSnapshot(name: "Риба в томатному соусі", nutrients: NutrientVector(energy: 120, protein: nil, fat: nil, carbohydrate: nil))
        let meal = MealEntry(
            slot: .lunch, state: .proposed, instant: instant("13:00", on: "2026-12-20"), zoneID: kyiv.zoneID,
            components: [MealComponent(food: fish, quantity: EnteredQuantity(150, .gram))]
        )
        _ = try await app.perform { try $0.add(meal, as: .consumed) }
        let model = ConversationModel(mode: .correction)
        await model.attach(DebugPictures.label, in: app)
        await say("було 200 г", to: model, in: app)
        let review = try label(model)
        #expect(review.isCorrecting && review.corrected?.portion.resolved?.amount == 200)
        await say("так", to: model, in: app)
        #expect(model.turns.last?.openChange != nil)
        await say("так", to: model, in: app)
        let meals = try await diary(app)
        #expect(meals.map(\.id) == [meal.id] && meals[0].totals[.energy].knownValue == 260)
    }

    /// The heading "на 100 г" is cut off, so the app has to ask first. The words wait for the answer.
    @Test func wordsWaitUntilTheLabelCanBeUsed() async throws {
        let app = await open("14:00"), model = ConversationModel(mode: .label)
        let table = DebugPictures.table(title: "Склад", rows: [
            ("Енергетична цінність", "130 ккал"), ("Білки", "5,2 г"), ("Жири", "8,1 г"), ("Вуглеводи", "8,3 г"),
        ])
        await model.attach([table], in: app)
        await say("вчора 200 г", to: model, in: app)
        let turn = try #require(model.turns.last), review = try label(model)
        #expect(!review.hasComposition && turn.unused == ["вчора 200 г"])
        review.products[0].setBasis(.per100g)
        review.update()
        await model.labelChanged(turn, in: app)
        let meal = review.entry.composer.meal
        #expect(day(meal) == "2026-12-20" && meal.totals[.energy].knownValue == 260 && turn.unused.isEmpty)
    }

    /// No name is printed on the back of the pack. The entry to correct is found once it is typed in.
    @Test func typingTheNameFindsTheEarlierEntry() async throws {
        let app = await open("14:00"), model = ConversationModel(mode: .correction)
        let yogurt = FoodSnapshot(name: "Йогурт", nutrients: NutrientVector(energy: 60, protein: nil, fat: nil, carbohydrate: nil))
        let meal = MealEntry(
            slot: .breakfast, state: .proposed, instant: instant("09:00", on: "2026-12-20"), zoneID: kyiv.zoneID,
            components: [MealComponent(food: yogurt, quantity: EnteredQuantity(150, .gram))]
        )
        _ = try await app.perform { try $0.add(meal, as: .consumed) }
        let table = DebugPictures.table(title: "Поживна цінність на 100 г", rows: [
            ("Енергетична цінність", "66 ккал"), ("Білки", "3,2 г"), ("Жири", "3,4 г"), ("Вуглеводи", "4,7 г"),
        ])
        await model.attach([table], in: app)
        await model.send(in: app)
        let turn = try #require(model.turns.last), review = try label(model)
        #expect(!review.isCorrecting)
        review.products[0].name = "Йогурт"
        review.update()
        await model.labelChanged(turn, in: app)
        #expect(review.isCorrecting && review.corrected?.contribution?[.energy]?.value == 99)
    }

    /// The pack lay on its side. The photo is shown, kept and sent upright, and the values are read from it.
    @Test(arguments: 1...3) func aSidewaysPhotoIsTurned(times: Int) async throws {
        let app = await open("14:00"), model = ConversationModel()
        let pages = try DebugPictures.label.map { page in try (0..<times).reduce(page) { data, _ in try #require(ImagePreparation.rotatedRight(data)) } }
        await model.attach(pages, in: app)
        await say("200 г", to: model, in: app)
        #expect(try label(model).entry.composer.meal.totals[.energy].knownValue == 260)
        let sizes = try DebugPictures.label.map { try #require(UIImage(data: $0)).size }
        #expect(model.turns.last?.pictures.map(\.image.size) == sizes)
        let draft = try await app.drafts.content(of: #require(app.drafts.open.first?.id), in: app)
        #expect(draft?.pictures.compactMap { UIImage(data: $0.data)?.size } == sizes)
    }

    @Test func aCodeBelongsToThePackItWasScannedFor() async throws {
        let app = await open("14:00"), model = ConversationModel()
        await model.look(up: "4820000000017", in: app)
        // The first photo shows no label, so the code waits for the next one.
        await model.attach([DebugPictures.plate], in: app)
        await model.send(in: app)
        await model.attach(DebugPictures.label, in: app)
        await say("200 г", to: model, in: app)
        #expect(try label(model).products.map { $0.food?.barcode } == ["4820000000017"])
        await say("так", to: model, in: app)

        await model.look(up: "4820000000093", in: app)
        await model.look(up: "4820000000017", in: app)
        await model.attach([DebugPictures.hardLabel], in: app)
        await model.send(in: app)
        #expect(try label(model).products.allSatisfy { $0.food?.barcode == nil }, "The code of another pack stays with that pack")
    }

    /// "Зніміть таблицю ближче": the better photo is saved, and the first one is not left behind.
    @Test func aBetterPhotoReplacesTheBadOne() async throws {
        let app = await open("14:00"), model = ConversationModel(mode: .label)
        await model.attach([DebugPictures.plate], in: app)
        await model.send(in: app)
        await model.attach(DebugPictures.label, in: app)
        await say("200 г", "так", to: model, in: app)
        #expect(try await diary(app).count == 1 && app.drafts.open.isEmpty)
    }

    // MARK: Menus

    private func order(_ menu: String, _ words: String = "", in app: AppModel) async -> OrderReview {
        let order = OrderReview([RecognizedImage(id: "text-1", text: menu)], message: ConversationMessage(text: words), draftID: nil)
        order.hearRequest(in: app)
        await order.refresh(in: app)
        return order
    }

    private let menu = "Юшка рибна 300 г 145 ₴\nСібас на грилі 350 г 420 ₴\nСкляна курка 350 г 239 ₴"

    /// Acceptance case S05, with the words sent together with the menu, and one after the other.
    @Test func bothDishesOfAnOrderStay() async throws {
        let app = await open("14:00"), together = await order(menu, "юшку з'їв, сібас забрав на вечерю", in: app)
        #expect(together.entries.map { $0.composer.meal.title } == ["Юшка рибна", "Сібас на грилі"])
        #expect(together.entries.map(\.composer.savesAsPlan) == [false, true])
        let apart = await order(menu, in: app)
        for words in ["юшку з'їв", "сібас забрав на вечерю"] { #expect(apart.hear(words, in: app)) }
        #expect(apart.entries.count == 2)
        // "Беру" and then "беру" something else is one order.
        let changed = await order(menu, in: app)
        for words in ["беру юшку", "беру скляну курку"] { #expect(changed.hear(words, in: app)) }
        #expect(changed.entries.map { $0.composer.meal.title } == ["Скляна курка"])
    }

    @Test func aDishTakesTheTimeFromTheWords() async throws {
        let app = await open("20:30"), first = await order(menu, in: app), second = await order(menu, in: app)
        #expect(first.hear("Порахуй як обід тільки скляну курку всю порцію", in: app))
        let lunch = try #require(first.entries.first).composer
        #expect(lunch.meal.slot == .lunch && day(lunch.meal) == "2026-12-21" && !lunch.savesAsPlan)
        #expect(second.hear("порахуй скляну курку, вчора на обід", in: app))
        let before = try #require(second.entries.first).composer
        #expect(before.meal.slot == .lunch && day(before.meal) == "2026-12-20" && !before.savesAsPlan)
    }

    @Test func aSecondPortionIsAnotherEntry() async throws {
        let app = await open("14:00"), order = await order(menu, in: app), dish = try #require(order.session.dishes.last)
        order.take(dish, in: app)
        order.take(dish, keepingOthers: true, in: app)
        for review in order.entries {
            #expect(await review.composer.save(in: app))
            review.isSaved = true
        }
        #expect(try await diary(app).count == 2)
    }

    @Test func aDishCanBeChosenAgainAfterItWasTakenBack() async throws {
        let app = await open("14:00"), model = ConversationModel(mode: .menu)
        await say(menu, "скляну курку", "так", to: model, in: app)
        #expect(try await diary(app).count == 1)
        try await model.undo(try #require(model.turns.last), in: app)
        await say("скляну курку", "так", to: model, in: app)
        #expect(try await diary(app).count == 1 && model.turns.last?.outcome != nil)
    }

    @Test func aRefusedDishLeavesNoHalfBehind() async throws {
        let app = await open("14:00"), order = await order(menu, in: app)
        #expect(order.hear("з'їм половину скляної курки, половину заберу", in: app) && order.entries.count == 2)
        #expect(order.hear("скляну курку відмовили", in: app) && order.entries.isEmpty)
    }

    @Test func aDishKeptForTomorrowCanBeEatenNow() async throws {
        let app = await open("20:30"), order = await order(menu, in: app)
        #expect(order.hear("половину скляної курки забрав на сніданок", in: app))
        let kept = try #require(order.entries.last)
        #expect(day(kept.composer.meal) == "2026-12-22" && kept.composer.savesAsPlan)
        kept.setEaten(true, in: app)
        #expect(day(kept.composer.meal) == "2026-12-21" && kept.composer.meal.instant <= app.clock.now && !kept.composer.savesAsPlan)
        kept.setEaten(false, in: app)
        #expect(day(kept.composer.meal) == "2026-12-22" && kept.composer.meal.slot == .breakfast && kept.composer.savesAsPlan)
    }

    /// "Додайте ще один знімок"
    @Test func anotherPageJoinsTheOrder() async throws {
        let app = await open("14:00"), model = ConversationModel(mode: .menu)
        await model.attach([DebugPictures.menu[0]], in: app)
        await model.send(in: app)
        let order = try #require(model.turns.last?.order), refused = try #require(order.session.dishes.first).name
        order.decline(refused)
        await model.attach([DebugPictures.menu[1]], in: app)
        await model.send(in: app)
        #expect(model.turns.last?.order?.session.pages.count == 2)
        #expect(model.turns.last?.order?.session.declined.map(\.name) == [refused])
        #expect(app.drafts.open.map(\.pictureCount) == [2])
    }

    // MARK: Suggestions

    @Test func anIdeaForTonightIsAPlan() async throws {
        let app = await open("14:00"), model = ConversationModel()
        for past in ["2026-12-19", "2026-12-20"] {
            let meal = MealEntry(
                title: "Лосось", slot: .dinner, state: .proposed, instant: instant("19:00", on: past), zoneID: kyiv.zoneID,
                components: [food("salmon_atlantic_farmed_cooked", 170)]
            )
            _ = try await app.perform { try $0.add(meal, as: .consumed) }
        }
        let now = app.clock.now, meals = try await diary(app)
        let idea = try #require(MealSuggestions.repeatable(from: meals, now: now, limit: 5).first)
        for (words, date, slot) in [("підбери вечерю", "2026-12-21", MealSlot.dinner), ("що з'їсти завтра на сніданок?", "2026-12-22", .breakfast)] {
            await say(words, to: model, in: app)
            let turn = try #require(model.turns.last)
            model.take(idea, for: turn, in: app)
            let taken = try #require(turn.openReview).composer
            #expect(taken.savesAsPlan && day(taken.meal) == date && taken.meal.slot == slot, "\(words)")
            await model.dismiss(turn, in: app)
        }
    }

    // MARK: Answers and changed pictures

    /// The person went on while the answer was on its way. Both versions stay, and a tap leads from one to the other.
    @Test func theOwnEntryComesBack() async throws {
        let app = await open("20:00"), draftID = UUID(), provenance = AnalysisProvenance(requestID: UUID(), provider: .openAIResponses, model: "vision-test")
        await app.drafts.keep(draftID, mode: .log, note: "плов 300 г", pictures: [("img-1", DebugPictures.plate)], in: app)
        await app.drafts.change(draftID, in: app) { try $0.startAnalysis(provenance) }
        await app.drafts.keep(draftID, mode: .log, note: "плов 300 г, салат 150 г", pictures: [("img-1", DebugPictures.plate)], in: app)
        let answer = DraftProposals(items: [seen("Рис", 150)])
        await app.drafts.change(draftID, in: app) { $0.receive(answer, for: provenance.requestID) }
        let model = ConversationModel()
        await model.open(draft: draftID, in: app)
        let turn = try #require(model.turns.last), own = turn.reviews.map(\.id)
        #expect(turn.subject.other != nil && !own.isEmpty)
        model.swapVersions(of: turn)
        #expect(turn.reviews.map(\.id) != own && turn.subject.showsAnswer)
        model.swapVersions(of: turn)
        #expect(turn.reviews.map(\.id) == own && !turn.subject.showsAnswer)
    }

    private func seen(_ name: String, _ grams: Rational) -> DraftProposal {
        let id = UUID(), food = FoodSnapshot(name: name, nutrients: NutrientVector())
        let quantity = EnteredQuantity(grams, .gram, low: grams - 40, high: grams + 40), evidence = QuantityEvidence(.visualEstimate)
        return DraftProposal(
            id: id, intent: .eaten, food: food, component: MealComponent(id: id, food: food, portion: .unknown(for: food)),
            offer: .init(quantity: quantity, meaning: .served, evidence: evidence), evidence: [.init(inputID: "img-1", text: name.lowercased())]
        )
    }

    /// Turning the photo to compare must not throw away what was paid for and checked.
    @Test func turningThePhotoKeepsTheAnswer() async throws {
        let app = await open("20:00"), model = try await answered([("Рис", 150)], in: app), turn = try #require(model.turns.last)
        var rice = try #require(turn.reviews.first?.composer.meal.components.first)
        rice.setPortion(EnteredQuantity(200, .gram))
        turn.reviews[0].composer.update(rice)
        await model.reread(turn, in: app)
        #expect(turn.reviews.first?.composer.meal.components.map { $0.portion.resolved?.amount } == [200])
    }

    /// The day was said before the amount, and the answer came last.
    @Test func anAnswerKeepsTheDayThatWasSaid() async throws {
        let app = await open("14:00"), draftID = UUID(), provenance = AnalysisProvenance(requestID: UUID(), provider: .openAIResponses, model: "vision-test")
        await app.drafts.keep(
            draftID, mode: .log, note: "вчора на обід кхмерська страва", laterWords: ["300 г"], pictures: [("img-1", DebugPictures.plate)], in: app
        )
        await app.drafts.change(draftID, in: app) { try $0.startAnalysis(provenance) }
        let answer = DraftProposals(items: [seen("Рис", 150)])
        await app.drafts.change(draftID, in: app) { $0.receive(answer, for: provenance.requestID) }
        let model = ConversationModel()
        await model.open(draft: draftID, in: app)
        let meal = try #require(model.turns.last?.openReview).composer.meal
        #expect(day(meal) == "2026-12-20" && meal.slot == .lunch)
    }

    /// The same name with other pixels is another picture, so the answer about the old one waits.
    @Test func aCroppedPhotoHoldsTheAnswer() async throws {
        let app = await open("14:00"), draftID = UUID(), provenance = AnalysisProvenance(requestID: UUID(), provider: .openAIResponses, model: "vision-test")
        await app.drafts.keep(draftID, mode: .log, note: nil, pictures: [("img-1", DebugPictures.plate)], in: app)
        await app.drafts.change(draftID, in: app) { try $0.startAnalysis(provenance) }
        await app.drafts.keep(draftID, mode: .log, note: nil, pictures: [("img-1", DebugPictures.hardLabel)], in: app)
        let answer = DraftProposals(items: [seen("Рис", 150)])
        await app.drafts.change(draftID, in: app) { $0.receive(answer, for: provenance.requestID) }
        #expect(try await app.load { try $0.find(AssistantDraft.self, draftID)?.value.comparison } != nil)
    }

    /// Read again on the next day, the thread claims nothing that was taken back.
    @Test func theThreadForgetsWhatWasTakenBack() async throws {
        let app = await open("14:00"), model = ConversationModel()
        await say("рис 200 г", "так", to: model, in: app)
        try await model.undo(try #require(model.turns.last), in: app)
        let again = ConversationModel()
        await again.loadHistory(in: app)
        #expect(again.history.allSatisfy { $0.role == .person })
    }

    @Test func theLibraryNoticeNamesTheValues() {
        #expect(tr("label.updatesEnergy", "Йогурт", "130 ккал", "145 ккал") == "Збережений продукт «Йогурт» оновиться: було 130 ккал, стане 145 ккал.")
    }
}
