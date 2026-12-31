import Foundation

/// Nutrients from supplements and from medication with an ingredient panel, by the day they were actually taken.
///
/// Every nutrient stands alone. Fish oil, omega-3, EPA and DHA contain each other and are never added together,
/// and calories printed on a label count once, as printed, and are never worked out from its macros too.
public struct SupplementIntake: Sendable, Equatable {
    /// What one dose added.
    public struct Contribution: Sendable, Hashable, Identifiable {
        public let dose: DoseEvent
        /// `nil` when the supplement has no panel, or one without a serving size.
        public let amount: LabelAmount?
        public var id: UUID { dose.id }
    }

    /// What a supplement without a panel may contain. Calories and macros are not in here: they count when a label
    /// declares them, and a tablet without a label must not keep a food day from being complete.
    private static let expected = Set(NutrientID.vitamins + NutrientID.minerals + NutrientID.fattyAcids)

    public let range: DayRange
    /// Totals per day, the form reports are built from. A day without doses is absent.
    public let days: [LocalDate: [NutrientID: NutrientTotal]]
    /// Doses taken in the range that can change a nutrient total.
    public let doses: [DoseEvent]
    /// Planned doses without an answer that leave a nutrient total open.
    public let unanswered: Int

    /// A dose that came due by `now` without an answer leaves its nutrients unknown on the planned date, because
    /// it may have been taken. `products` supplies the labels for those; recorded doses carry their own.
    public init(
        range: DayRange, calendar: ReportingCalendar, ledger: DoseLedger, products: [MedicationProduct], now: Date
    ) {
        self.range = range
        var days: [LocalDate: [NutrientID: NutrientTotal]] = [:]
        func add(_ label: ProductLabel, units: Rational?, on date: LocalDate) {
            let amounts = units.flatMap { label.panel?.contribution(units: $0) }
            for nutrient in Self.concerned(by: label) {
                let sum = days[date]?[nutrient] ?? .empty
                days[date, default: [:]][nutrient] = sum + NutrientTotal(amounts?[nutrient], of: nutrient)
            }
        }

        doses = ledger.doses.filter { dose in
            dose.status.isIntake && range.contains(calendar.localDate(of: dose.instant))
                && !Self.concerned(by: dose.label).isEmpty
        }
        for dose in doses { add(dose.label, units: dose.units, on: calendar.localDate(of: dose.instant)) }
        let labels = Dictionary(products.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        var unanswered = 0
        for entry in ledger.unanswered(on: range, by: now) {
            guard let label = labels[entry.occurrence.productID], !Self.concerned(by: label).isEmpty else { continue }
            add(label, units: nil, on: entry.occurrence.slot.date)
            unanswered += 1
        }
        self.unanswered = unanswered
        self.days = days
    }

    public static func load(
        _ range: DayRange, calendar: ReportingCalendar, now: Date, from reader: RecordReading
    ) throws -> SupplementIntake {
        SupplementIntake(
            range: range, calendar: calendar, ledger: try .load(range, calendar: calendar, from: reader),
            products: try reader.fetch(MedicationProduct.self, .all).map(\.value), now: now
        )
    }

    /// Nutrients that a dose of this product changes or leaves open. Nobody expects vitamins from a medication
    /// without a panel; from a supplement they do.
    private static func concerned(by label: ProductLabel) -> Set<NutrientID> {
        if let panel = label.panel { return Set(panel.amountsPerServing.keys) }
        return label.category == .supplement ? expected : []
    }

    public subscript(_ nutrient: NutrientID) -> NutrientTotal {
        days.values.compactMap { $0[nutrient] }.reduce(.empty, +)
    }

    /// Doses behind one nutrient, for the "where does this come from" list.
    public func contributions(of nutrient: NutrientID) -> [Contribution] {
        doses.filter { Self.concerned(by: $0.label).contains(nutrient) }.map { dose in
            let amounts = dose.units.flatMap { dose.label.panel?.contribution(units: $0) }
            return Contribution(dose: dose, amount: amounts?[nutrient])
        }
    }
}

/// One nutrient by where it came from. `known` is a subtotal unless `coverage` is `.complete`, and only a
/// complete value may be called enough or too little.
public struct NutrientIntakeAmount: Sendable, Hashable {
    public let food: NutrientTotal
    /// Supplements and medication with a panel.
    public let supplements: NutrientTotal
    public var combined: NutrientTotal { food + supplements }
}

/// Nutrients from food and from doses over the days of `supplements`.
public struct NutrientIntake: Sendable, Equatable {
    public let supplements: SupplementIntake
    private let food: NutrientTotals
    /// Days without a single food entry. Unknown, unless the person marked the day complete.
    private let daysWithoutFood: NutrientTotal
    private let days: [DayIntake]

    public init(food: IntakeLedger, supplements: SupplementIntake) {
        self.supplements = supplements
        days = supplements.range.days.compactMap { food[$0] }
        self.food = days.map(\.totals).reduce(into: NutrientTotals()) { $0.merge($1) }
        let fed = days.count { !$0.consumed.isEmpty }, fasted = days.count { $0.consumed.isEmpty && $0.isMarkedComplete }
        daysWithoutFood = NutrientTotal(known: 0, knownCount: fasted, unknownCount: supplements.range.count - fed - fasted)
    }

    public var range: DayRange { supplements.range }

    public subscript(_ nutrient: NutrientID) -> NutrientIntakeAmount {
        NutrientIntakeAmount(food: food[nutrient] + daysWithoutFood, supplements: supplements[nutrient])
    }

    /// Known amount per day, over the days on which food or a dose stated one. A day that was marked complete without any
    /// food is a known zero, and a day nobody wrote anything about is left out. The reports count the same way. `nil` when
    /// no day is left.
    public func perDay(_ nutrient: NutrientID) -> (amount: Rational, days: Int)? {
        let stated = days.count { day in
            let isStatedByFood = day.consumed.isEmpty ? day.isMarkedComplete : day.totals[nutrient].knownCount > 0
            return isStatedByFood || (supplements.days[day.date]?[nutrient]?.knownCount ?? 0) > 0
        }
        return stated > 0 ? (self[nutrient].combined.known / Rational(stated), stated) : nil
    }

    /// Nutrients that food or a label states, known or not.
    public var nutrients: Set<NutrientID> {
        supplements.days.values.reduce(into: food.nutrients) { $0.formUnion($1.keys) }
    }
}

extension NutrientTotal {
    fileprivate init(_ amount: LabelAmount?, of nutrient: NutrientID) {
        guard case .known(let value)? = amount else {
            self.init(known: 0, knownCount: 0, unknownCount: 1)
            return
        }
        // Through the shared type, so "less than" and approximate values follow the same rules as food.
        var totals = NutrientTotals()
        totals.add(NutrientVector([nutrient: value]))
        self = totals[nutrient]
    }
}
