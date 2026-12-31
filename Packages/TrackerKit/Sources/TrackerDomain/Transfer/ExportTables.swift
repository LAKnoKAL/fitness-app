import Foundation

extension ExportContent {
    /// One spreadsheet file.
    public struct Table: Sendable, Identifiable {
        /// Names the file.
        public let id: String
        public let table: CSVTable
    }

    /// The content as spreadsheets. Amounts are taken as they are; this only puts them into columns.
    public var tables: [Table] {
        var tables = [
            Table(id: "meals", table: DiaryTables.mealComponents(meals, calendar: calendar)),
            Table(id: "days", table: DiaryTables.dailySummary(startedDays, supplements: supplements)),
            Table(id: "nutrients", table: DiaryTables.nutrients(startedDays, supplements: supplements)),
            Table(id: "goals", table: goalTable),
        ]
        if parts.contains(.weight) { tables.append(Table(id: "weight", table: weightTable)) }
        if let doses { tables.append(Table(id: "doses", table: doseTable(doses))) }
        if parts.contains(.health) {
            tables.append(Table(id: "activity", table: activityTable))
            tables.append(Table(id: "workouts", table: workoutTable))
        }
        if parts.contains(.notes) { tables.append(Table(id: "notes", table: noteTable)) }
        if let profile { tables.append(Table(id: "profile", table: profileTable(profile))) }
        return tables
    }

    private var goalTable: CSVTable {
        func row(_ metric: GoalMetric, _ period: ReportPeriod, _ start: LocalDate, _ target: GoalTarget?, isOneOff: Bool, _ note: String?) -> [CSVCell] {
            [
                .date(start), .code("metric", metric.description), .code("period", period.rawValue), .flag(isOneOff),
                target.map { .code("style", $0.style.rawValue) } ?? .code("style", "none"), .number(ifKnown: target?.value),
                .number(ifKnown: target?.upper), .code("goal_unit", metric.unit), parts.contains(.notes) ? .text(note ?? "") : .empty,
            ]
        }
        return CSVTable(
            columns: ["from", "metric", "period", "one_off", "style", "value", "upper", "goal_unit", "note"],
            rows: goals.map { row($0.metric, $0.period, $0.effectiveFrom, $0.target, isOneOff: false, nil) }
                + oneOffs.map { row($0.metric, $0.period, $0.start, $0.target, isOneOff: true, $0.note) }
        )
    }

    private var weightTable: CSVTable {
        CSVTable(columns: ["date", "time", "weight_kg", "weight_source"], rows: weights.map { entry in
            [
                .date(calendar.localDate(of: entry.instant)), .time(calendar.localTime(of: entry.instant)), .number(entry.kilograms),
                .code("weight_source", entry.source.rawValue),
            ]
        })
    }

    /// Planned doses with their answers, then what was taken without a plan.
    ///
    /// Both times of a row are in the zone of the plan. In the zone of the diary a dose taken on time in another country
    /// would look hours late. `exact_time` is "no" when only the part of the day is known.
    private func doseTable(_ ledger: DoseLedger) -> CSVTable {
        let labels = Dictionary(products.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        func taken(_ dose: DoseEvent?, in zoneID: String) -> [CSVCell] {
            guard let dose, dose.status.isIntake else { return [.empty, .empty, .empty, .empty] }
            let clock = ReportingCalendar(zoneID: zoneID)
            return [
                .date(clock.localDate(of: dose.instant)), .time(clock.localTime(of: dose.instant)), .flag(dose.part == nil),
                .number(ifKnown: dose.units),
            ]
        }
        func words(_ dose: DoseEvent?) -> [CSVCell] {
            parts.contains(.notes) ? [.text(dose?.reason ?? ""), .text(dose?.note ?? "")] : [.empty, .empty]
        }
        func product(_ label: ProductLabel?) -> [CSVCell] {
            [
                .text(label?.name ?? ""), label?.strength.map { .text($0.values.map(\.canonicalText).joined(separator: "/") + " " + $0.unit) } ?? .empty,
                label.map { $0.customUnit.map { .text($0) } ?? .code("dose_unit", $0.unit.rawValue) } ?? .empty,
            ]
        }
        let planned = ledger.entries.filter { $0.occurrence.instant <= now || $0.dose != nil }.map { entry in
            let occurrence = entry.occurrence
            return [CSVCell.date(occurrence.slot.date), .time(occurrence.time), .text(occurrence.zoneID)]
                + product(entry.dose?.label ?? labels[occurrence.productID])
                + [.number(occurrence.units), .code("dose_state", entry.state(at: now, overdueAfterMinutes: overdueAfterMinutes).rawValue)]
                + taken(entry.dose, in: occurrence.zoneID) + words(entry.dose)
        }
        let unplanned = ledger.doses.filter { $0.planned == nil }.map { dose in
            [CSVCell.empty, .empty, .text(dose.zoneID)] + product(dose.label) + [.empty, .code("dose_state", dose.status.rawValue)]
                + taken(dose, in: dose.zoneID) + words(dose)
        }
        return CSVTable(
            columns: ["planned_date", "planned_time", "zone", "product", "strength", "dose_unit", "planned_units", "dose_state", "taken_date",
                      "taken_time", "exact_time", "taken_units", "reason", "note"],
            rows: planned + unplanned
        )
    }

    /// `whole_day` is "no" when Health did not record all day, so the numbers are only a part. The estimate is calculated
    /// and stands apart from them, also on days without any Health data.
    private var activityTable: CSVTable {
        let measured = Dictionary(activity.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
        return CSVTable(
            columns: ["date", "active_energy_kcal", "resting_energy_kcal", "steps", "exercise_minutes", "whole_day", "burn_estimate_kcal"],
            rows: Set(measured.keys).union(estimates.keys).sorted().map { date in
                let day = measured[date]
                return [.date(date)]
                    + [HealthMetric.activeEnergy, .restingEnergy, .steps, .exerciseMinutes].map { .number(ifKnown: day?[$0].value) }
                    + [day.map { .flag($0.limits.isEmpty && $0.historyLimited.isEmpty) } ?? .empty, .number(ifKnown: estimates[date])]
            }
        )
    }

    /// The length leaves out pauses, as far as Health knows them.
    private var workoutTable: CSVTable {
        CSVTable(columns: ["date", "start", "end", "workout", "length_min", "workout_energy_kcal", "distance_m"], rows: workouts.map { workout in
            [
                .date(calendar.localDate(of: workout.start)), .time(calendar.localTime(of: workout.start)),
                .time(calendar.localTime(of: workout.end)), .code("workout", String(workout.activityCode)),
                .number(workout.minutes(in: workout.start..<max(workout.start, workout.end)), places: 0),
                .number(ifKnown: workout.kilocalories), .number(ifKnown: workout.meters),
            ]
        })
    }

    private var noteTable: CSVTable {
        CSVTable(columns: ["date", "meal", "food", "note", "record_id"], rows: meals.compactMap { meal in
            guard let note = meal.note, !note.isEmpty else { return nil }
            return [
                .date(calendar.localDate(of: meal.instant)), .code("meal", meal.slot.rawValue), .text(meal.displayName), .text(note),
                .text(meal.id.uuidString),
            ]
        })
    }

    private func profileTable(_ profile: BodyProfile) -> CSVTable {
        CSVTable(columns: ["birth_year", "height_cm", "weight_kg", "goal_weight_kg"], rows: [[
            .number(ifKnown: profile.birthYear.map { Rational($0) }), .number(ifKnown: profile.heightCentimeters),
            .number(ifKnown: profile.weightKilograms), .number(ifKnown: goalWeight?.value),
        ]])
    }
}

extension GoalMetric {
    /// Unit of the numbers in a target.
    fileprivate var unit: String {
        switch self {
        case .nutrient(let id): id.definition.unit.rawValue
        case .activeEnergy, .totalBurnReference: "kcal"
        case .steps: "steps"
        case .trainingSessions: "sessions"
        case .trainingMinutes: "minutes"
        case .weight: "kg"
        case .adherence: "share"
        }
    }
}
