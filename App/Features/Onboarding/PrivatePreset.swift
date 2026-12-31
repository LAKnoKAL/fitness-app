import Foundation
import TrackerDomain

/// Optional starting values from `App/Private/PrivateProfile.json`. The file is git-ignored, exists only
/// on the owner's machine, and is offered for review: nothing in it applies until it is confirmed.
struct PrivatePreset: Decodable {
    struct Targets: Decodable { let energy: Rational?, protein: Rational?, fat: Rational?, carbohydrate: Rational? }

    let age: Int?
    let heightCentimeters: Rational?
    let weightKilograms: Rational?
    let goalWeightKilograms: Rational?
    let coefficient: RestingEstimate.Coefficient?
    let isLactoseIntolerant: Bool?
    let targets: Targets?
    /// Unverified planning number. Never shown as measured burn.
    let maintenanceReference: Rational?
    /// How the person usually lives, the lower end of it: a goal that is met on an ordinary day.
    let stepsPerDay: Rational?
    let trainingsPerWeek: Rational?
    let trainingMinutes: Rational?
    /// For the optional estimate of a whole day. 1.2 is a day at a desk.
    let activityFactor: Rational?

    static func bundled() -> PrivatePreset? {
        // Tests take screenshots, and those must not show anybody's real values.
        guard !LaunchConfiguration.current().usesFakeServices, let url = Bundle.main.url(forResource: "PrivateProfile", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PrivatePreset.self, from: data)
    }
}
