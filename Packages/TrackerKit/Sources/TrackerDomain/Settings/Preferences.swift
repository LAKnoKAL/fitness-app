import Foundation

public enum AppLanguage: String, Sendable, Hashable, Codable, CaseIterable {
    case ukrainian = "uk"
    case english = "en"
}

public enum EnergyDisplayUnit: String, Sendable, Hashable, Codable, CaseIterable { case kcal, kJ }
public enum MassDisplayUnit: String, Sendable, Hashable, Codable, CaseIterable { case metric, imperial }

public struct DietPreferences: Sendable, Hashable, Codable {
    public enum Priority: String, Sendable, Hashable, Codable, CaseIterable { case protein, calories, price }

    /// Intolerance and allergy follow different rules: lactose-free dairy suits one and not the other.
    public var isLactoseIntolerant = false
    public var hasMilkAllergy = false
    /// Free-text foods to avoid. Matched locally, never sent anywhere.
    public var exclusions: [String] = []
    public var priority: Priority = .protein

    public init() {}
}

/// Only what the optional resting estimate needs. Every field may stay empty.
public struct BodyProfile: Sendable, Hashable, Codable {
    public var birthYear: Int?
    public var heightCentimeters: Rational?
    public var weightKilograms: Rational?
    public var goalWeightKilograms: Rational?
    public var coefficient: RestingEstimate.Coefficient?

    public init() {}
}

public struct ReminderPreferences: Sendable, Hashable, Codable {
    /// Off by default: the lock screen shows a generic text.
    public var showsNamesOnLockScreen = false
    /// Off by default: "Taken" in a notification opens the app to confirm product, amount and last dose.
    public var recordsFromNotification = false
    public var snoozeMinutes = 15
    /// After this long an unanswered dose is listed as overdue.
    public var overdueAfterMinutes = 60
    /// When morning, midday and evening doses are due. Schedules name the part of the day, and this is its hour.
    public var morning = LocalTime(hour: 8, minute: 0)!
    public var midday = LocalTime(hour: 13, minute: 0)!
    public var evening = LocalTime(hour: 19, minute: 0)!

    public init() {}
}

/// Settings that belong to the diary and travel with an export. Consents, tokens and permission
/// states are deliberately not here.
public struct Preferences: DiaryRecord, Hashable {
    public static let kind = RecordKind.preferences
    public static let recordID = StableID.make("preferences", "main")

    public var id = Preferences.recordID
    public var language: AppLanguage = .ukrainian
    public var energyUnit: EnergyDisplayUnit = .kcal
    public var massUnit: MassDisplayUnit = .metric
    public var reportingZoneID = ReportingCalendar.defaultZoneID
    public var weekStart: Weekday = .monday
    /// Country whose packages are looked up by barcode, as ISO 3166-1 alpha-2. Recipes differ between countries.
    public var market = "UA"
    public var diet = DietPreferences()
    public var profile = BodyProfile()
    public var expenditure: ExpenditureModel = .none
    public var reminders = ReminderPreferences()
    /// Upper amounts the person typed in. The app never fills one in.
    public var upperReferences: [PersonalUpperReference] = []
    public var hasFinishedOnboarding = false

    public init() {}

    /// One limit per nutrient. `nil` removes it.
    public mutating func setUpperReference(_ limit: PersonalUpperReference?, for nutrient: NutrientID) {
        upperReferences.removeAll { $0.nutrient == nutrient }
        if let limit { upperReferences.append(limit) }
        upperReferences.sort { $0.id < $1.id }
    }

    public var calendar: ReportingCalendar { ReportingCalendar(zoneID: reportingZoneID, weekStart: weekStart) }
    public var numberStyle: NumberStyle { NumberStyle(languageCode: language.rawValue) }
}

// MARK: - Coding

/// Settings saved by an older version lack the newer fields. Those start with their defaults, and the rest is kept.
extension KeyedDecodingContainer {
    fileprivate func value<Value: Decodable>(_ key: Key, or fallback: Value) throws -> Value {
        try decodeIfPresent(Value.self, forKey: key) ?? fallback
    }
}

extension DietPreferences {
    private enum CodingKeys: String, CodingKey { case isLactoseIntolerant, hasMilkAllergy, exclusions, priority }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isLactoseIntolerant = try container.value(.isLactoseIntolerant, or: isLactoseIntolerant)
        hasMilkAllergy = try container.value(.hasMilkAllergy, or: hasMilkAllergy)
        exclusions = try container.value(.exclusions, or: exclusions)
        priority = try container.value(.priority, or: priority)
    }
}

extension ReminderPreferences {
    private enum CodingKeys: String, CodingKey {
        case showsNamesOnLockScreen, recordsFromNotification, snoozeMinutes, overdueAfterMinutes, morning, midday, evening
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showsNamesOnLockScreen = try container.value(.showsNamesOnLockScreen, or: showsNamesOnLockScreen)
        recordsFromNotification = try container.value(.recordsFromNotification, or: recordsFromNotification)
        snoozeMinutes = try container.value(.snoozeMinutes, or: snoozeMinutes)
        overdueAfterMinutes = try container.value(.overdueAfterMinutes, or: overdueAfterMinutes)
        morning = try container.value(.morning, or: morning)
        midday = try container.value(.midday, or: midday)
        evening = try container.value(.evening, or: evening)
    }
}

extension Preferences {
    private enum CodingKeys: String, CodingKey {
        case id, language, energyUnit, massUnit, reportingZoneID, weekStart, market, diet, profile, expenditure, reminders
        case upperReferences, hasFinishedOnboarding
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.value(.id, or: id)
        language = try container.value(.language, or: language)
        energyUnit = try container.value(.energyUnit, or: energyUnit)
        massUnit = try container.value(.massUnit, or: massUnit)
        reportingZoneID = try container.value(.reportingZoneID, or: reportingZoneID)
        weekStart = try container.value(.weekStart, or: weekStart)
        market = try container.value(.market, or: market)
        diet = try container.value(.diet, or: diet)
        profile = try container.value(.profile, or: profile)
        expenditure = try container.value(.expenditure, or: expenditure)
        reminders = try container.value(.reminders, or: reminders)
        upperReferences = try container.value(.upperReferences, or: upperReferences)
        hasFinishedOnboarding = try container.value(.hasFinishedOnboarding, or: hasFinishedOnboarding)
    }
}
