/// Outcome counts for scheduled doses that were due by a cutoff. As-needed doses are never in here.
public struct AdherenceCounts: Sendable, Hashable, Codable {
    public var taken: Int
    public var partial: Int
    public var skipped: Int
    public var unlogged: Int

    public init(taken: Int = 0, partial: Int = 0, skipped: Int = 0, unlogged: Int = 0) {
        self.taken = taken
        self.partial = partial
        self.skipped = skipped
        self.unlogged = unlogged
    }

    public var eligible: Int { taken + partial + skipped + unlogged }

    /// Fully taken / due. `nil` means nothing was due, shown as "N/A" and never as 0 % or 100 %.
    public var ratio: Rational? { eligible == 0 ? nil : Rational(taken, eligible) }

    /// Periods and products combine by adding counts, never by averaging percentages.
    public static func + (lhs: AdherenceCounts, rhs: AdherenceCounts) -> AdherenceCounts {
        AdherenceCounts(taken: lhs.taken + rhs.taken, partial: lhs.partial + rhs.partial,
                        skipped: lhs.skipped + rhs.skipped, unlogged: lhs.unlogged + rhs.unlogged)
    }
}
