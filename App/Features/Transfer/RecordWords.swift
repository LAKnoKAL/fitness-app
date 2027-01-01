import Foundation
import TrackerDomain

/// A stored record in a few words, for lists that mix every kind of record.
struct RecordWords {
    let display: Display
    let calendar: ReportingCalendar
    let today: LocalDate
    var labels: [UUID: ProductLabel] = [:]

    struct Line: Hashable {
        /// What it is and when, the same for both versions of a record in most cases.
        let title: String
        /// What it says. A schedule and the settings take more than one line.
        let content: [String]
    }

    func line(_ envelope: RecordEnvelope) -> Line {
        (try? read(envelope)) ?? Line(title: RecordGroup(envelope.key.kind)?.name ?? "", content: [Display.unknown])
    }

    /// Two versions next to each other. Settings are many, so only the ones that differ are named.
    func lines(_ mine: RecordEnvelope?, _ theirs: RecordEnvelope) -> (mine: Line?, theirs: Line) {
        guard let mine, let here = settings(mine), let there = settings(theirs) else { return (mine.map(line), line(theirs)) }
        let title = tr("transfer.group.preferences"), pairs = zip(here, there).filter { $0 != $1 }
        return (Line(title: title, content: pairs.map(\.0)), Line(title: title, content: pairs.map(\.1)))
    }

    /// "змінено 14 грудня, 12:30"
    func changed(_ envelope: RecordEnvelope) -> String {
        tr("transfer.changedAt", date(envelope.updatedAt) + ", " + display.time(envelope.updatedAt))
    }

    private func read(_ envelope: RecordEnvelope) throws -> Line {
        func value<R: DiaryRecord>(_ type: R.Type) throws -> R { try RecordCoding.decode(type, from: envelope).value }
        switch envelope.key.kind {
        case .meal: return meal(try value(MealEntry.self))
        case .food:
            let food = try value(FoodItem.self).snapshot
            let energy = display.energy(food.nutrients[.energy]?.value) + " / " + display.measure(food.basis.amount, food.basis.unit)
            return Line(title: food.name, content: [energy + ", " + tr("source.\(food.source.kind.rawValue)").lowercasedFirst])
        case .recipe:
            let recipe = try value(Recipe.self)
            return Line(title: recipe.name, content: [recipe.ingredients.map(ingredient).joined(separator: ", ")])
        case .batch:
            let batch = try value(Batch.self)
            return Line(title: batch.name + ", " + date(batch.createdAt), content: [display.total(.energy, batch.totals[.energy])])
        case .dayReview:
            let review = try value(DayReview.self), isNote = review.note != nil && !review.intakeComplete
            let mark = isNote ? nil : tr(review.intakeComplete ? "today.dayComplete" : "chart.partial")
            return Line(title: day(review.date), content: [mark, review.note].compactMap(\.self))
        case .weight:
            let weight = try value(WeightEntry.self)
            return Line(title: tr("weight.title") + ", " + date(weight.instant), content: [display.bodyWeight(weight.kilograms)])
        case .goal:
            let goal = try value(GoalRevision.self), text = goalText(goal.metric)
            return Line(
                title: text.name + ", " + tr("goals.per.\(goal.period.rawValue)").lowercased(),
                content: [tr("goals.fromValue", display.dayText(goal.effectiveFrom), text.target(goal.target).lowercasedFirst)]
            )
        case .goalOverride:
            let oneOff = try value(GoalOverride.self), text = goalText(oneOff.metric)
            return Line(
                title: text.name + ", " + display.period(calendar.range(oneOff.period, containing: oneOff.start)), content: [text.target(oneOff.target)]
            )
        case .product:
            let product = try value(MedicationProduct.self)
            return Line(title: product.label.name, content: [display.productDetail(product.label), product.directions].compactMap(\.self))
        case .schedule: return schedule(try value(ScheduleRevision.self))
        case .dose:
            let dose = try value(DoseEvent.self)
            let units = dose.status.isIntake ? ", " + display.units(dose.units, of: dose.label) : ""
            let planned = dose.planned.map { plan in
                hour(plan.part, ReportingCalendar(zoneID: plan.zoneID ?? dose.zoneID).localTime(of: plan.instant), on: plan.slot.date)
            }
            let taken = hour(dose.part, calendar.localTime(of: dose.instant), on: calendar.localDate(of: dose.instant))
            return Line(title: dose.label.name + ", " + (planned ?? taken), content: [display.state(of: dose) + units])
        case .occurrence:
            let dose = try value(Occurrence.self)
            return Line(
                title: product(dose.productID) + ", " + hour(dose.part, dose.time, on: dose.slot.date),
                content: [dose.doseID == nil ? tr("dose.state.unlogged") : tr("dose.recorded").lowercasedFirst]
            )
        case .stock:
            let stock = try value(StockEntry.self), label = labels[stock.productID]
            let units = label.map { display.units(stock.units, of: $0) } ?? display.amount(stock.units)
            return Line(title: product(stock.productID) + ", " + date(stock.instant), content: [units])
        case .habit:
            let habit = try value(FoodHabit.self)
            let amount = habit.quantity.map { ", " + display.quantity($0) } ?? ""
            return Line(title: "«" + habit.spelling + "»", content: [habit.food.name + amount])
        case .preferences: return Line(title: tr("transfer.group.preferences"), content: settings(envelope) ?? [])
        case .draft, .message: return Line(title: "", content: [])
        }
    }

    // MARK: Food

    private func meal(_ meal: MealEntry) -> Line {
        let state = meal.state == .consumed ? nil : tr("meal.state.\(meal.state.rawValue)").lowercased()
        return Line(
            title: tr("meal.\(meal.slot.rawValue)") + ", " + display.dayText(calendar.localDate(of: meal.instant)),
            content: [[meal.displayName, display.total(.energy, meal.totals[.energy]), state].compactMap(\.self)
                .filter { !$0.isEmpty }.joined(separator: ", ")]
        )
    }

    private func ingredient(_ component: MealComponent) -> String { component.food.name + " " + display.portion(component) }

    // MARK: Schedules

    /// The same words as on the screen of the product. Two plans that differ never read alike.
    private func schedule(_ schedule: ScheduleRevision) -> Line {
        let plan = schedule.plan, label = labels[schedule.productID]
        let times = label.map { display.times(plan, of: $0) }
            ?? plan.slots.sorted { $0.time < $1.time }.map { display.hour(of: $0) + ", " + display.amount($0.units) }
        let rings = plan.remindersEnabled || plan.recurrence == .asNeeded ? nil : tr("schedule.alertsOff.short").capitalizedFirst
        let span = schedule.effectiveUntil.map { tr("transfer.inForceUntil", date(schedule.effectiveFrom), date($0)) }
            ?? tr("transfer.inForceFrom", date(schedule.effectiveFrom))
        return Line(
            title: product(schedule.productID),
            content: [display.recurrence(plan.recurrence)] + times + [display.period(plan, today: today), rings, span].compactMap(\.self)
        )
    }

    private func hour(_ part: DosePart?, _ time: LocalTime, on date: LocalDate) -> String {
        display.dayText(date) + ", " + display.hour(part, time).lowercasedFirst
    }

    // MARK: Settings

    /// Every setting with its name, always in the same order. `nil` for another kind of record.
    private func settings(_ envelope: RecordEnvelope) -> [String]? {
        guard envelope.key.kind == .preferences, let value = try? RecordCoding.decode(Preferences.self, from: envelope).value else { return nil }
        let profile = value.profile, reminders = value.reminders, diet = value.diet
        func yes(_ isOn: Bool) -> String { tr("transfer.flag.\(isOn ? "yes" : "no")") }
        let named: [(String, String)] = [
            (tr("settings.language"), value.language == .ukrainian ? "Українська" : "English"),
            (tr("settings.energyUnit"), tr("common.unit.\(value.energyUnit.rawValue)")),
            (tr("settings.massUnit"), tr("settings.\(value.massUnit.rawValue)")),
            (tr("settings.zone"), display.zone(value.calendar.zoneID)),
            (tr("settings.weekStart"), display.weekdayName(value.weekStart)),
            (tr("cloud.market"), Localizer.locale.localizedString(forRegionCode: value.market) ?? value.market),
            (tr("settings.lactose"), yes(diet.isLactoseIntolerant)),
            (tr("settings.milkAllergy"), yes(diet.hasMilkAllergy)),
            (tr("settings.exclusions"), diet.exclusions.isEmpty ? Display.unknown : diet.exclusions.joined(separator: ", ")),
            (tr("settings.menuPriority"), tr("settings.priority.\(diet.priority.rawValue)")),
            (tr("settings.birthYear"), profile.birthYear.map { String($0) } ?? Display.unknown),
            (tr("settings.height"), profile.heightCentimeters.map { display.number($0) + "\u{00A0}" + tr("common.unit.cm") } ?? Display.unknown),
            (tr("settings.profile") + ", " + tr("weight.title").lowercasedFirst, display.bodyWeight(profile.weightKilograms)),
            (tr("settings.coefficient"), tr("settings.coefficient.\(profile.coefficient.map { $0 == .male ? "male" : "female" } ?? "none")")),
            (tr("energy.estimate"), estimate(value.expenditure)),
        ] + DosePart.allCases.map { part in
            (tr("reminder.title") + ", " + tr("dose.slot.\(part.rawValue)").lowercasedFirst, reminders.time(of: part).text)
        } + [
            (tr("reminder.showNames"), yes(reminders.showsNamesOnLockScreen)),
            (tr("reminder.recordDirectly"), yes(reminders.recordsFromNotification)),
            (tr("reminder.snooze"), display.duration(minutes: reminders.snoozeMinutes)),
            (tr("reminder.overdue"), display.duration(minutes: reminders.overdueAfterMinutes)),
            (tr("coverage.limit"), value.upperReferences.isEmpty ? Display.unknown : value.upperReferences.map(limit).joined(separator: "; ")),
        ]
        return named.map { $0 + ": " + $1 }
    }

    /// "вітамін D 100 мкг, їжа й препарати"
    private func limit(_ reference: PersonalUpperReference) -> String {
        display.name(reference.nutrient).lowercasedFirst + " " + display.nutrient(reference.nutrient, reference.value) + ", "
            + tr("coverage.scope.\(reference.scope.rawValue)").lowercasedFirst
    }

    private func estimate(_ model: ExpenditureModel) -> String {
        if case .manual(let kilocalories) = model { return tr("energy.perDay", display.energy(kilocalories)) }
        return model == .none ? tr("energy.model.none") : ExpenditureText.source(of: model, display)
    }

    // MARK: Names

    private func goalText(_ metric: GoalMetric) -> GoalText {
        GoalText(metric: metric, display: display, productNames: labels.mapValues(\.name))
    }
    private func product(_ id: UUID) -> String { labels[id]?.name ?? tr("report.deletedProduct") }
    private func day(_ day: LocalDate) -> String { display.dayText(day, weekday: true) }
    /// The hour of a weight or of a new package says nothing, so it is left out.
    private func date(_ instant: Date) -> String { display.dayText(calendar.localDate(of: instant)) }
}
