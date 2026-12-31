import Foundation
import Testing
@testable import TrackerDomain

@Suite struct PreferencesTests {
    @Test func everySettingSurvivesSaving() throws {
        var preferences = Preferences()
        preferences.language = .english
        preferences.energyUnit = .kJ
        preferences.massUnit = .imperial
        preferences.reportingZoneID = "Europe/Warsaw"
        preferences.weekStart = .sunday
        preferences.market = "PL"
        preferences.diet.isLactoseIntolerant = true
        preferences.diet.hasMilkAllergy = true
        preferences.diet.exclusions = ["риба"]
        preferences.diet.priority = .price
        preferences.profile.heightCentimeters = 180
        preferences.expenditure = .manual(kilocalories: 2500)
        preferences.reminders.showsNamesOnLockScreen = true
        preferences.reminders.recordsFromNotification = true
        preferences.reminders.snoozeMinutes = 30
        preferences.reminders.overdueAfterMinutes = 90
        preferences.reminders.morning = LocalTime(hour: 7, minute: 30)!
        preferences.reminders.midday = LocalTime(hour: 12, minute: 0)!
        preferences.reminders.evening = LocalTime(hour: 21, minute: 0)!
        preferences.setUpperReference(PersonalUpperReference(nutrient: .vitaminD, value: 50, scope: .total, note: "лікар"), for: .vitaminD)
        preferences.hasFinishedOnboarding = true
        let data = try JSONEncoder().encode(preferences)
        #expect(try JSONDecoder().decode(Preferences.self, from: data) == preferences)
        // A field that is added later and forgotten in the decoder would silently go back to its default.
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object.count == Mirror(reflecting: preferences).children.count)
    }

    @Test func aNutrientHasOneLimitAtMost() {
        var preferences = Preferences()
        preferences.setUpperReference(PersonalUpperReference(nutrient: .vitaminD, value: 50, scope: .total), for: .vitaminD)
        preferences.setUpperReference(PersonalUpperReference(nutrient: .iron, value: 20, scope: .supplementsOnly), for: .iron)
        preferences.setUpperReference(PersonalUpperReference(nutrient: .vitaminD, value: 40, scope: .supplementsOnly), for: .vitaminD)
        #expect(preferences.upperReferences.map(\.value) == [20, 40])
        preferences.setUpperReference(nil, for: .iron)
        #expect(preferences.upperReferences.map(\.nutrient) == [.vitaminD])
    }

    /// Written before newer fields existed.
    @Test func olderSettingsKeepWhatTheyHaveAndGetDefaults() throws {
        let old = Data(#"{"language":"en","diet":{"isLactoseIntolerant":true},"reminders":{"snoozeMinutes":5}}"#.utf8)
        let preferences = try JSONDecoder().decode(Preferences.self, from: old)
        #expect(preferences.language == .english && preferences.diet.isLactoseIntolerant && preferences.reminders.snoozeMinutes == 5)
        #expect(preferences.id == Preferences.recordID && preferences.market == "UA" && preferences.weekStart == .monday)
        #expect(preferences.reminders.morning.text == "08:00" && preferences.reminders.evening.text == "19:00")
        #expect(preferences.reminders.overdueAfterMinutes == 60 && preferences.diet.priority == .protein)
    }
}
