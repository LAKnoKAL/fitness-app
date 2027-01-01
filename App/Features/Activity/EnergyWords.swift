import Foundation
import TrackerDomain

/// Words around the energy of one day. A deficit is no praise and a surplus is no warning.
struct EnergyWords {
    let energy: DayEnergy
    let display: Display

    /// The whole day, or the part of it that was recorded.
    var burn: Rational? { energy.burn ?? energy.burnSoFar }
    var balance: Rational? { energy.balance ?? energy.balanceSoFar }
    private var isRunning: Bool { energy.issues.contains(.dayRunning) }
    /// A finished day that cannot count as whole.
    private var isPatchy: Bool { energy.burn == nil && energy.burnSoFar != nil && !isRunning }

    /// Says which hours the number covers.
    var burnTitle: String {
        isPatchy ? tr("energy.burnRecorded") : until("energy.burnedBy") ?? tr("energy.burnedAllDay")
    }

    /// With hours missing, the real burn is higher than what was recorded.
    var burnValue: String {
        (isPatchy || energy.gap != nil ? "≥\u{00A0}" : "") + display.energy(burn, unit: false)
    }

    /// "Без даних близько 1,5 год"
    var gap: String? { energy.gap.map { Self.gap($0, display) } }

    /// In half hours, because samples say it no better.
    static func gap(_ time: TimeInterval, _ display: Display) -> String {
        let halves = Int((time / 1800).rounded())
        return halves < 2 ? tr("energy.gapHalfHour") : tr("energy.gap", display.number(Rational(halves, 2), places: 1, trimmingZeros: true))
    }

    /// "−500 ккал", or "≤ −500 ккал" with hours of burn missing. A word instead of a number that nobody can know yet.
    var balanceValue: String {
        balance.map { (energy.gap == nil ? "" : "≤\u{00A0}") + display.energy($0, signed: true) } ?? tr("energy.unknown")
    }

    var balanceTitle: String { (balance == nil ? nil : until("energy.balanceBy")) ?? tr("energy.balance") }

    var balanceMeaning: String? {
        balance.map { balance in
            if energy.gap == nil { return tr(balance.isZero ? "energy.even" : balance.isNegative ? "energy.deficit" : "energy.surplus") }
            // More was burned than is known. Zero is a deficit then, and a surplus may be none.
            return tr(balance.isPositive ? "energy.surplusRecorded" : "energy.deficit")
        }
    }

    /// The one thing that matters most, for places with room for a few words.
    var shortReason: String? {
        let first = energy.issues.first
        // Food without calories hides the balance of a running day, and no later sample brings it back.
        if first == .dayRunning, energy.issues.contains(.unresolvedFood) { return tr("energy.short.unresolvedFood") }
        if first == .dayRunning, let ateSince { return tr("energy.short.ateSince", ateSince) }
        return first.map { tr("energy.short.\($0.rawValue)") }
    }

    /// Food was logged after this time, and what was burned since has not arrived.
    var ateSince: String? { energy.ateSince && burn != nil ? energy.recordedUntil.map(display.time) : nil }

    private func until(_ key: String) -> String? {
        guard isRunning, let until = energy.recordedUntil else { return nil }
        return tr(key, display.time(until))
    }
}

extension AppModel {
    /// "сьогодні, 19:35" or "19 грудня, 08:02".
    func moment(_ instant: Date) -> String {
        let day = calendar.localDate(of: instant), isNear = abs(today.days(until: day)) <= 1
        return (isNear ? display.dayTitle(day, today: today).lowercased() : display.dayText(day)) + ", " + display.time(instant)
    }
}
