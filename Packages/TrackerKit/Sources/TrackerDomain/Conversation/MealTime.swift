import Foundation

extension MealEntry {
    /// The meal at the time the words say, for food that is taken from a menu or a list instead of being written: "порахуй скляну
    /// курку, вчора на обід". What they leave open stays as it is. `nil` when they say nothing about when.
    public func dated(
        by text: String, now: Date, calendar: ReportingCalendar, selectedDay: LocalDate
    ) -> (meal: MealEntry, isPlan: Bool)? {
        let context = ConversationContext(now: now, calendar: calendar, language: .ukrainian, selectedDay: selectedDay)
        let note = ConversationNote(ConversationMessage(text: text), in: context), engine = ConversationEngine(context)
        guard let reading = note.moments.first(where: { !$0.isEmpty }) else { return nil }
        let when = engine.moment(of: reading, in: note), day = context.day(of: when)
        var copy = self
        if reading.slot != nil || reading.dayPart != nil || reading.time != nil { copy.slot = when.slot }
        copy.instant = reading.time == nil ? copy.slot.instant(on: day, isPlan: when.isPlan, now: now, in: calendar) : when.instant
        copy.timePrecision = reading.time == nil ? .mealSlot : when.precision
        return (copy, when.isPlan)
    }
}

extension ConversationContext {
    /// Food of this entry that is in the diary that day already, in the same amount.
    public func repeats(in meal: MealEntry) -> [EntryProposal.PossibleRepeat] { ConversationEngine(self).repeats(in: meal) }
}
