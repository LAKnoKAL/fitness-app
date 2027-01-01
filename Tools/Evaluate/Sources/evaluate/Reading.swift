import Foundation
import TrackerAdapters
import TrackerDomain
import TrackerInbox

/// What the app makes of the photos of one case, through the same code as on the phone.
struct Reading {
    var label: LabelReading?
    /// The column that belongs to the one in `case.json`, as the app would save it.
    var food: FoodSnapshot?
    /// Values the app asks for instead of guessing.
    var asked: Set<String> = []
    var dishes: [MenuDish] = []
    /// What the typed words and the photos make together.
    var eatenGrams: Rational?
    var eatenEnergy: Rational?

    enum Problem: Error, CustomStringConvertible {
        case noPicture(String)
        var description: String { switch self { case .noPicture(let name): "\(name) is no picture" } }
    }

    private static let calendar = ReportingCalendar(zoneID: "Europe/Kyiv")
    private static let day = LocalDate(iso: "2026-01-15")!
    private static let now = calendar.instant(on: day, at: .noon)

    init(_ item: Case, in folder: URL) async throws {
        var images: [RecognizedImage] = []
        for name in item.photos {
            guard let picture = ImagePreparation.upright(contentsOf: folder.appending(path: name)) else { throw Problem.noPicture(name) }
            images.append(try await VisionRecognizer().recognize(picture, id: name))
        }
        switch item.kind {
        case .label: read(images, item)
        case .menu: read(images, eaten: item.eaten)
        }
    }

    private mutating func read(_ images: [RecognizedImage], _ item: Case) {
        // One case is one product, and the person who took the photos says so.
        guard let label = LabelParser.read(images, areSameProduct: true).first else { return }
        self.label = label
        var panel = label.preferredPanel
        if case .printed(let basis)? = item.label?.basis {
            panel = label.panels.first { $0.basis.map(Self.text) == basis } ?? panel
        }
        let result = label.food(from: panel)
        food = result.snapshot
        asked = Set((result.unreadable.map(\.field) + result.conflicts.map(\.field)).compactMap { field in
            if case .nutrient(let id, _) = field { id.rawValue } else { nil }
        })
        guard let note = item.eaten?.note, let food else { return }
        let component = MealComponent(food: food, portion: .unknown(for: food))
        let context = ConversationContext(now: Self.now, calendar: Self.calendar, language: .ukrainian, selectedDay: Self.day)
        let reply = context.reply(to: ConversationMessage(text: note), about: [PendingReview(meal: Self.meal([component]), isPlan: false)])
        if case .changed(let review, _) = reply { count([review.meal]) }
    }

    private mutating func read(_ images: [RecognizedImage], eaten: Case.Eaten?) {
        var session = OrderSession()
        session.add(images)
        dishes = session.dishes
        guard let note = eaten?.note else { return }
        var meals: [MealEntry] = []
        for case .choose(let choice) in OrderAnswer.read(note, about: session, now: Self.now, calendar: Self.calendar) {
            guard let id = choice.ids.first, choice.eaten.isPositive, (try? session.choose(
                id, eaten: choice.eaten, count: choice.count, without: choice.without, keepingOthers: true
            )) != nil else { continue }
            if let meal = try? session.proposal(for: id, slot: .lunch, instant: Self.now, zoneID: Self.calendar.zoneID) { meals.append(meal) }
        }
        count(meals)
    }

    private mutating func count(_ meals: [MealEntry]) {
        let components = meals.flatMap(\.components), amounts = components.compactMap(\.portion.resolved?.amount)
        guard !components.isEmpty, amounts.count == components.count else { return }
        if components.allSatisfy({ $0.food.basis.unit == .gram }) { eatenGrams = amounts.reduce(0, +) }
        let energies = meals.map { $0.totals[.energy].knownValue }
        if !energies.contains(nil) { eatenEnergy = energies.compactMap(\.self).reduce(0, +) }
    }

    private static func meal(_ components: [MealComponent]) -> MealEntry {
        MealEntry(slot: .lunch, state: .proposed, instant: now, zoneID: calendar.zoneID, components: components, origin: EntryOrigin(.label))
    }

    /// "100 g", "330 ml"
    static func text(_ measure: Measure) -> String {
        measure.amount.canonicalText + " " + (measure.unit == .milliliter ? "ml" : measure.unit == .gram ? "g" : measure.unit.rawValue)
    }
}
