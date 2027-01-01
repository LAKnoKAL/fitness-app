import Foundation
import Testing
import TrackerDomain
@testable import Tracker

/// An order from a menu, from the words to the diary.
@MainActor
@Suite(.serialized) struct OrderReviewTests {
    private struct Clock: TimeSource { let now: Date }

    private let kyiv = ReportingCalendar(zoneID: "Europe/Kyiv")
    private let menu = """
        Скляна курка
        курка, соус теріякі, кунжут
        350 г 239 ₴
        Рис з овочами
        рис, броколі, морква
        200 г 95 ₴
        Сібас на грилі
        сібас, лимон
        250 г 420 ₴
        """

    private func open(_ time: String) async -> AppModel {
        var configuration = LaunchConfiguration(
            storeDirectory: .temporaryDirectory.appending(path: "app-tests-" + UUID().uuidString, directoryHint: .isDirectory)
        )
        configuration.clock = Clock(now: kyiv.instant(on: LocalDate(iso: "2026-12-21")!, at: LocalTime(text: time)!))
        configuration.usesFakeServices = true
        let app = AppModel(configuration: configuration)
        await app.open()
        return app
    }

    private func order(_ words: String = "", draft: UUID? = nil) -> OrderReview {
        OrderReview([RecognizedImage(id: "text-1", text: menu)], message: ConversationMessage(text: words), draftID: draft)
    }

    private func meals(in app: AppModel) async throws -> [MealEntry] {
        try await app.load { try $0.fetch(MealEntry.self).map(\.value) }.filter { $0.state == .consumed || $0.state == .planned }
    }

    /// "Скасувати", then the same dishes again from the draft that came back. The second one was lost without a word.
    @Test func anOrderThatWasTakenBackCanBeLoggedAgain() async throws {
        let app = await open("13:00"), draft = UUID()
        let first = order(draft: draft)
        #expect(first.hear("порахуй скляну курку і рис", in: app))
        for entry in first.entries { #expect(await entry.composer.save(in: app)) }
        #expect(try await meals(in: app).count == 2)
        for entry in first.entries.reversed() { try await app.undo(#require(entry.composer.savedOperationID)) }
        #expect(try await meals(in: app).isEmpty)

        let second = order(draft: draft)
        #expect(second.hear("порахуй половину скляної курки і половину рису", in: app))
        for entry in second.entries { #expect(await entry.composer.save(in: app)) }
        let saved = try await meals(in: app)
        #expect(Set(saved.map(\.displayName)) == ["Скляна курка", "Рис з овочами"])
        #expect(saved.allSatisfy { $0.components.allSatisfy { $0.portion.entered.fraction == Rational(1, 2) } })
    }

    /// At 16:30 the clock says snack. The person says lunch, in the first message or in a later one.
    @Test func theMealThatIsNamedLastCounts() async throws {
        let app = await open("16:30"), quiet = order()
        #expect(quiet.hear("Порахуй як обід тільки скляну курку всю порцію", in: app))
        #expect(quiet.entries.map(\.composer.meal.slot) == [.lunch] && !quiet.entries[0].composer.savesAsPlan)
        let asked = order("підбери вечерю")
        #expect(asked.hear("беру рис", in: app))
        #expect(asked.entries.map(\.composer.meal.slot) == [.dinner])
        #expect(asked.hear("беру рис на обід", in: app))
        #expect(asked.entries.map(\.composer.meal.slot) == [.lunch])
    }

    @Test func halfNowAndTheRestTomorrow() async throws {
        let app = await open("13:00"), review = order()
        #expect(review.hear("з'їв половину скляної курки, решту завтра", in: app))
        #expect(review.entries.map(\.composer.savesAsPlan) == [false, true])
        #expect(review.entries.map { kyiv.localDate(of: $0.composer.meal.instant).iso } == ["2026-12-21", "2026-12-22"])
        for entry in review.entries { #expect(await entry.composer.save(in: app)) }
        #expect(try await meals(in: app).map(\.state.rawValue).sorted() == ["consumed", "planned"])
    }

    @Test func whatCouldNotBeCountedIsSaid() async throws {
        let app = await open("13:00"), review = order()
        #expect(review.hear("беру скляну курку без рису, і ще піцу", in: app))
        #expect(review.entries.count == 1 && review.notCounted == ["піцу"] && review.notApplied == ["без рису"])
        #expect(review.hear("беру рис без моркви", in: app))
        #expect(review.notCounted.isEmpty && review.notApplied.isEmpty)
        #expect(review.entries.map(\.composer.meal.displayName) == ["Рис з овочами, без моркви"])
        // "It is gone" without a name means the dish on screen, whatever its title says.
        #expect(review.hear("цього вже немає", in: app) && review.entries.isEmpty && review.session.declined.map(\.name) == ["Рис з овочами"])
    }

    /// "Підбери обід без риби" must not end in the sea bass.
    @Test func whatTheRequestRulesOutIsNotAdvised() async throws {
        let app = await open("13:00"), review = order("підбери обід без курки")
        review.hearRequest(in: app)
        #expect(review.without == ["курки"])
        await review.refresh(in: app)
        let advice = try #require(review.advice)
        #expect(advice.setAside.map(\.dish.name) == ["Скляна курка"] && advice.recommendation != nil)
        #expect(review.hear("без риби", in: app) && review.without == ["курки", "риби"])
        review.allow("курки")
        await review.refresh(in: app)
        #expect(review.advice?.setAside.map(\.dish.name) == ["Сібас на грилі"])
        // With a dish on screen the words are about that one, and its review takes the rice out.
        #expect(review.hear("беру рис", in: app) && !review.hear("без моркви", in: app))
    }

    /// The sheet was closed to look at Today. What a tap decided about the menu is still decided.
    @Test func aDraftRemembersWhatWasTurnedDown() async throws {
        let app = await open("13:00"), draft = UUID()
        await app.drafts.keep(draft, mode: .menu, note: nil, pictures: [("img-1", DebugPictures.plate)], in: app)
        let first = order(draft: draft)
        await first.refresh(in: app)
        let refused = try #require(first.advice?.recommendation?.dish.name)
        first.decline(refused)
        (first.size, first.proteinGoal) = (.light, 40)
        await first.refresh(in: app)
        let again = order(draft: draft)
        await again.refresh(in: app)
        #expect(again.session.declined.map(\.name) == [refused] && again.size == .light && again.proteinGoal == 40)
        #expect(again.advice?.recommendation?.dish.name != refused)
    }

    /// The person wrote down the real values last week. They come before a guess from the ingredients.
    @Test func anOwnRecordComesBeforeTheEstimate() async throws {
        let app = await open("13:00")
        let known = FoodSnapshot(
            name: "Скляна курка", basis: Measure(1, .serving), nutrients: NutrientVector(energy: 610, protein: 38, fat: nil, carbohydrate: nil),
            state: .asPrepared, source: FoodSource(kind: .manual)
        )
        _ = try await app.update { _ in
            var transaction = DiaryTransaction(action: .saveDraft, isUserVisible: false)
            try transaction.create(FoodItem(snapshot: known))
            return transaction
        }
        let review = order()
        await review.refresh(in: app)
        let advice = try #require(review.advice), all = [advice.recommendation, advice.fallback].compactMap(\.self) + advice.alternatives + advice.outranked.map(\.dish)
        let dish = try #require(all.first { $0.dish.name == "Скляна курка" })
        #expect(dish.estimate.basis == .record && dish.estimate.range(of: .energy)?.usual == 610)
        #expect(review.hear("беру скляну курку", in: app))
        #expect(review.entries.first?.composer.meal.totals[.energy].knownValue == 610)
    }

    /// Entries keep the names they were saved with, so they have to be in the language of the app from the start.
    @Test func ingredientsAreInTheLanguageOfTheApp() async throws {
        let app = await open("13:00")
        try await app.changePreferences { $0.language = .english }
        let review = order()
        #expect(review.hear("беру рис", in: app))
        let names = try #require(review.entries.first).composer.meal.components.map(\.food.name)
        #expect(!names.isEmpty && names.allSatisfy { $0.unicodeScalars.allSatisfy(\.isASCII) }, "\(names)")
    }
}
