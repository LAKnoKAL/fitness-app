/// What a new reporting zone does to the diary, shown before the zone is saved.
///
/// Records keep their instants. Only the day they are listed under can change.
public struct ZoneChangePreview: Sendable, Equatable {
    public struct Move: Sendable, Hashable, Identifiable {
        public let record: RecordKey
        public let from: LocalDate
        public let to: LocalDate
        public var id: RecordKey { record }
    }

    /// Records that change their day, in the order they happened.
    public let moves: [Move]

    /// Days that gain or lose something. A "complete" mark belongs to the date, so these deserve another look.
    public var days: [LocalDate] { Set(moves.flatMap { [$0.from, $0.to] }).sorted() }

    public init(meals: [MealEntry], weights: [WeightEntry], from old: ReportingCalendar, to new: ReportingCalendar) {
        let records = meals.filter { $0.state != .voided }.map { ($0.key, $0.instant) }
            + weights.map { ($0.key, $0.instant) }
        moves = records.sorted { ($0.1, $0.0.id.uuidString) < ($1.1, $1.0.id.uuidString) }.compactMap { key, instant in
            let from = old.localDate(of: instant), to = new.localDate(of: instant)
            return from == to ? nil : Move(record: key, from: from, to: to)
        }
    }
}
