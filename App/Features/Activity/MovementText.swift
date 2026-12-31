import Foundation
import TrackerDomain

/// Steps, minutes and workouts in words. None of them adds calories: they are already inside active energy.
enum MovementText {
    static func steps(_ report: Report, _ display: Display) -> String {
        report[.steps]?.figure.actual.map { display.number($0) } ?? tr("activity.noData")
    }

    static func minutes(_ value: Rational, _ display: Display) -> String {
        tr("activity.minutes", display.number(value))
    }

    /// "18:00–19:30, 82 хв без пауз, 5,6 км". When the workout goes on after midnight, `minutes` are only a part of it.
    static func detail(of workout: HealthWorkout, minutes: Rational?, goesOn: Bool = false, _ display: Display) -> String {
        let span = display.time(workout.start) + "–" + display.time(workout.end)
        let hasPauses = workout.recordedTime.map { workout.end.timeIntervalSince(workout.start) - $0 >= 60 } ?? false
        let length = minutes.map {
            goesOn ? tr("activity.minutesThisDay", display.number($0))
                : hasPauses ? tr("activity.minutesWithoutPauses", display.number($0)) : Self.minutes($0, display)
        }
        let distance = workout.meters.map { tr("activity.kilometers", display.number($0 / 1000, places: 2, trimmingZeros: true)) }
        return [span, length, distance].compactMap(\.self).joined(separator: ", ")
    }

    static func name(of workout: HealthWorkout) -> String {
        tr("activity.workout.\(names[workout.activityCode] ?? "other")")
    }

    /// Health's activity type numbers. Codes from a newer iOS are shown as "Workout".
    private static let names: [Int: String] = [
        1: "americanFootball", 2: "archery", 3: "australianFootball", 4: "badminton", 5: "baseball", 6: "basketball",
        7: "bowling", 8: "boxing", 9: "climbing", 10: "cricket", 11: "crossTraining", 12: "curling", 13: "cycling",
        14: "dance", 15: "dance", 16: "elliptical", 17: "riding", 18: "fencing", 19: "fishing", 20: "functionalStrength",
        21: "golf", 22: "gymnastics", 23: "handball", 24: "hiking", 25: "hockey", 26: "hunting", 27: "lacrosse",
        28: "martialArts", 29: "mindAndBody", 30: "mixedCardio", 31: "paddling", 32: "play", 33: "recovery",
        34: "racquetball", 35: "rowing", 36: "rugby", 37: "running", 38: "sailing", 39: "skating", 40: "snowSports",
        41: "football", 42: "softball", 43: "squash", 44: "stairStepper", 45: "surfing", 46: "swimming",
        47: "tableTennis", 48: "tennis", 49: "trackAndField", 50: "strength", 51: "volleyball", 52: "walking",
        53: "waterFitness", 54: "waterPolo", 55: "waterSports", 56: "wrestling", 57: "yoga", 58: "barre", 59: "core",
        60: "crossCountrySkiing", 61: "downhillSkiing", 62: "flexibility", 63: "intervals", 64: "jumpRope",
        65: "kickboxing", 66: "pilates", 67: "snowboarding", 68: "stairs", 69: "stepTraining", 70: "wheelchairWalk",
        71: "wheelchairRun", 72: "taiChi", 73: "mixedCardio", 74: "handCycling", 75: "discSports", 76: "fitnessGaming",
        77: "dance", 78: "dance", 79: "pickleball", 80: "cooldown", 82: "multisport", 83: "transition", 84: "diving",
    ]
}
