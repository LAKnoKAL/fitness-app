import Foundation

/// Per-day facts for every day a report touches. The period and the one before it are both cut from here.
struct ReportFacts: Sendable {
    let today: LocalDate
    let input: ReportInput
    let training: [LocalDate: TrainingDay]
    private let ledger: IntakeLedger
    private let activity: [LocalDate: ActivityDay]
    private let dayEnergy: [LocalDate: DayEnergy]
    private let trend: WeightTrend

    private typealias Reading = (value: Rational?, coverage: MetricCoverage)

    init(range: DayRange, today: LocalDate, input: ReportInput, calendar: ReportingCalendar, now: Date) {
        self.today = today
        self.input = input
        let ledger = IntakeLedger(range: range, calendar: calendar, meals: input.meals, reviews: input.reviews)
        // One total per day. If a day arrives twice the newer read wins and nothing is added up.
        let activity = Dictionary(input.activity.map { ($0.date, $0) }) { $0.refreshedAt > $1.refreshedAt ? $0 : $1 }
        self.ledger = ledger
        self.activity = activity
        dayEnergy = Dictionary(uniqueKeysWithValues: ledger.days.filter { $0.date <= today }.map { day in
            (day.date, DayEnergy(
                intake: day, supplementEnergy: input.supplements[day.date]?[.energy] ?? .empty,
                activity: activity[day.date], now: now, calendar: calendar
            ))
        })
        trend = WeightTrend(entries: input.weights, calendar: calendar)
        training = Self.training(input.workouts, over: range, calendar: calendar)
    }

    private static func training(
        _ workouts: [HealthWorkout], over range: DayRange, calendar: ReportingCalendar
    ) -> [LocalDate: TrainingDay] {
        var result: [LocalDate: TrainingDay] = [:]
        for workout in workouts.sorted(by: { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }) {
            let first = calendar.localDate(of: workout.start)
            let last = max(first, calendar.localDate(of: workout.end))
            guard let touched = range.intersection(DayRange(start: first, end: last.adding(days: 1))) else { continue }
            for date in touched.days {
                let minutes = workout.minutes(in: calendar.interval(of: date))
                guard date == first || minutes.isPositive else { continue }
                result[date, default: TrainingDay(date: date)].parts.append(TrainingDay.Part(
                    workoutID: workout.id, startsHere: date == first, minutes: minutes
                ))
            }
        }
        return result
    }

    // MARK: One metric

    /// Nutrients in label order, then activity, weight and adherence.
    func metrics(in range: DayRange) -> [ReportMetric] {
        var nutrients: Set<NutrientID> = [.energy, .protein, .fat, .carbohydrate]
        var products = Set(input.adherence.keys)
        for day in ledger.days where range.contains(day.date) {
            nutrients.formUnion(day.totals.nutrients)
            nutrients.formUnion(day.plannedTotals.nutrients)
            if let taken = input.supplements[day.date] { nutrients.formUnion(taken.keys) }
        }
        var hasDoses = !products.isEmpty
        for goal in input.goals.metrics {
            switch goal {
            case .nutrient(let id): nutrients.insert(id)
            case .adherence(let product):
                hasDoses = true
                if let product { products.insert(product) }
            default: break
            }
        }
        let known = NutrientID.allKnown.filter(nutrients.contains)
        let other = nutrients.subtracting(known).sorted { $0.rawValue < $1.rawValue }
        var result = (known + other).map(ReportMetric.nutrient)
        result += [.activeEnergy, .restingEnergy, .totalBurn, .balance, .steps, .exerciseMinutes]
        result += [.trainingSessions, .trainingMinutes, .weight]
        if hasDoses { result.append(.adherence(nil)) }
        return result + products.sorted { $0.uuidString < $1.uuidString }.map { .adherence($0) }
    }

    func point(_ metric: ReportMetric, on date: LocalDate, target: GoalTarget? = nil) -> DayPoint {
        let reading = date <= today ? reading(metric, on: date) : (nil, .unavailable)
        return DayPoint(
            date: date, value: reading.value, coverage: reading.coverage, target: target,
            describesDay: !isOnlyFromSupplements(metric, on: date)
        )
    }

    /// Calories and macros come from food. What a supplement adds to a day without any record is no day of eating.
    private func isOnlyFromSupplements(_ metric: ReportMetric, on date: LocalDate) -> Bool {
        guard case .nutrient(let id) = metric, [.energy, .macro].contains(id.definition.group), let day = ledger[date] else {
            return false
        }
        return day.consumed.isEmpty && !day.isMarkedComplete
    }

    func figure(_ metric: ReportMetric, over range: DayRange) -> MetricFigure {
        switch metric {
        case .weight:
            return MetricFigure(
                endpoint: range.isEmpty ? nil : trend.window(endingOn: range.last).mean, days: range.count,
                observedDays: trend.days(in: range).count
            )
        case .adherence(let product):
            return MetricFigure(adding: range.days.map { $0 <= today ? doses(product, on: $0) : AdherenceCounts() })
        default:
            return MetricFigure(adding: range.days.map { point(metric, on: $0) })
        }
    }

    private func reading(_ metric: ReportMetric, on date: LocalDate) -> Reading {
        let energy = dayEnergy[date]
        switch metric {
        case .nutrient(let id): return nutrient(id, on: date)
        case .activeEnergy: return reading(activity[date]?[.activeEnergy])
        case .restingEnergy: return reading(activity[date]?[.restingEnergy])
        case .steps: return reading(activity[date]?[.steps])
        case .exerciseMinutes: return reading(activity[date]?[.exerciseMinutes])
        case .totalBurn: return (energy?.burn, .usable)
        case .balance: return (energy?.balance, .usable)
        case .trainingSessions, .trainingMinutes: return training(metric, on: date)
        case .weight: return (trend[date], .usable)
        case .adherence(let product):
            let counts = doses(product, on: date)
            return (counts.ratio, counts.coverage)
        }
    }

    private func reading(_ reading: MetricReading?) -> Reading {
        (reading?.value, reading?.coverage ?? .unavailable)
    }

    private func nutrient(_ id: NutrientID, on date: LocalDate) -> Reading {
        guard let day = ledger[date] else { return (nil, .unavailable) }
        if id == .energy { return (dayEnergy[date]?.intake, day.isComplete ? .usable : .partial) }
        let food = day.totals[id], taken = input.supplements[date]?[id]
        // Nothing eaten on a day the person marked complete is a real zero.
        let fasted = day.isMarkedComplete && day.consumed.isEmpty
        let known = [fasted ? 0 : food.knownValue, taken?.knownValue].compactMap { $0 }
        let isWhole = day.isMarkedComplete && (fasted || food.coverage == .complete) && (taken?.unknownCount ?? 0) == 0
        return (known.isEmpty ? nil : known.sum(), isWhole ? .usable : .partial)
    }

    private func training(_ metric: ReportMetric, on date: LocalDate) -> Reading {
        let parts = training[date]?.parts ?? [], day = activity[date]
        // A day without workouts is zero only when workouts are readable at all, and on this day too. Where Health has
        // nothing else about the day either, nobody wore a watch and nobody can tell.
        let hasOther = [HealthMetric.activeEnergy, .restingEnergy, .steps, .exerciseMinutes].contains { day?[$0].value != nil }
        let isReadable = hasOther && day?.historyLimited.contains(.workouts) == false && !input.workouts.isEmpty
        guard !parts.isEmpty || isReadable else { return (nil, .unavailable) }
        let isWhole = day.map {
            !$0.limits.contains(.readBeforeDayEnded) && !$0.historyLimited.contains(.workouts)
        } ?? false
        let value = metric == .trainingSessions
            ? Rational(parts.filter(\.startsHere).count) : parts.map(\.minutes).sum()
        return (value, isWhole ? .usable : .partial)
    }

    private func doses(_ product: UUID?, on date: LocalDate) -> AdherenceCounts {
        if let product { return input.adherence[product]?[date] ?? AdherenceCounts() }
        return input.adherence.values.compactMap { $0[date] }.reduce(AdherenceCounts(), +)
    }

    /// How much "less than" label values could add to a known sum.
    func lessThanBound(_ metric: ReportMetric, on dates: [LocalDate]) -> Rational {
        guard case .nutrient(let id) = metric else { return 0 }
        return dates.flatMap { [ledger[$0]?.totals[id].upToExtra, input.supplements[$0]?[id]?.upToExtra] }
            .compactMap { $0 }.sum()
    }

    // MARK: Sections

    func days(in range: DayRange) -> [Report.Day] {
        ledger.days.filter { range.contains($0.date) }.map { day in
            let status: Report.Day.Status = if day.date > today {
                .upcoming
            } else if day.isComplete {
                .complete
            } else if day.isUnlogged {
                day.date == today ? .open : .unlogged
            } else {
                .partial
            }
            return Report.Day(
                date: day.date, status: status, intake: day, supplements: input.supplements[day.date] ?? [:],
                doses: input.adherence.compactMapValues { $0[day.date] }
            )
        }
    }

    func sources(of metric: ReportMetric, in range: DayRange, elapsed: DayRange) -> NutrientSources? {
        guard case .nutrient(let id) = metric else { return nil }
        let days = ledger.days.filter { range.contains($0.date) }
        let started = days.filter { elapsed.contains($0.date) }
        return NutrientSources(
            food: started.map { $0.totals[id] }.reduce(.empty, +),
            supplements: started.compactMap { input.supplements[$0.date]?[id] }.reduce(.empty, +),
            planned: days.map { $0.plannedTotals[id] }.reduce(.empty, +)
        )
    }

    func gap(_ metric: ReportMetric, over range: DayRange) -> TimeInterval {
        switch metric {
        case .totalBurn: energy(over: range).gap
        case .balance: energy(over: range).balanceGap
        default: 0
        }
    }

    func energy(over range: DayRange) -> EnergyStatement {
        EnergyStatement(days: range.days.compactMap { dayEnergy[$0] })
    }

    func modeled(over range: DayRange) -> ModeledSeries {
        let days = range.days.map { ($0, ModeledExpenditure(input.expenditure, profile: input.profile, on: $0)) }
        let known = days.compactMap(\.1.kilocaloriesPerDay)
        return ModeledSeries(
            points: days.map { DayPoint(date: $0, value: $1.kilocaloriesPerDay, coverage: .usable) },
            total: known.isEmpty ? nil : known.sum(),
            reasons: days.reduce(into: []) { if case .unavailable(let reasons) = $1.1 { $0.formUnion(reasons) } }
        )
    }

    func weight(over elapsed: DayRange, startingAt start: LocalDate) -> WeightReport {
        let before = trend.window(endingOn: start.adding(days: -1))
        let end = elapsed.isEmpty ? before : trend.window(endingOn: elapsed.last)
        return WeightReport(
            observations: trend.days(in: elapsed), trend: elapsed.days.map(trend.window(endingOn:)), start: before,
            end: end, change: WeightChange(from: before, to: end),
            recentChange: trend.recentChange(endingOn: end.range.last),
            measuredDays: trend.days(in: DayRange(start: min(end.range.start, elapsed.start), end: end.range.end))
        )
    }
}

extension DayRange {
    /// The first days, or all of them when there are fewer.
    func prefix(_ count: Int) -> DayRange {
        DayRange(start: start, end: min(end, start.adding(days: max(count, 0))))
    }
}
