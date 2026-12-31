import Foundation
import Testing
@testable import TrackerDomain

@Suite struct ModeledExpenditureTests {
    private let today = day("2026-12-21")

    private func profile(
        born: Int? = 1990, height: Rational? = 175, weight: Rational? = 80, _ coefficient: RestingEstimate.Coefficient? = .male
    ) -> BodyProfile {
        var profile = BodyProfile()
        profile.birthYear = born
        profile.heightCentimeters = height
        profile.weightKilograms = weight
        profile.coefficient = coefficient
        return profile
    }

    private func formula(_ factor: Rational, _ profile: BodyProfile) -> ModeledExpenditure {
        ModeledExpenditure(.formula(activityFactor: factor), profile: profile, on: today)
    }

    /// E06 and E07 through the whole model, with the birth year standing in for the age.
    @Test func restingCasesFromTheFixtures() throws {
        for row in try Acceptance.load().resting {
            let coefficient = try #require(RestingEstimate.Coefficient(rawValue: row.coefficient))
            let person = profile(born: today.year - row.years, height: row.cm, weight: row.kg, coefficient)
            #expect(formula(1, person) == .estimate(kilocaloriesPerDay: row.expected), "\(row.id)")
            #expect(formula("1.4", person).kilocaloriesPerDay == row.expected * "1.4", "\(row.id)")
        }
    }

    @Test func missingInputsAreNamedAndNothingIsGuessed() {
        #expect(formula("1.4", profile(born: nil)) == .unavailable([.birthYearMissing]))
        #expect(formula("1.4", profile(height: nil)) == .unavailable([.heightMissing]))
        #expect(formula("1.4", BodyProfile())
            == .unavailable([.birthYearMissing, .heightMissing, .weightMissing, .coefficientMissing]))
        #expect(ModeledExpenditure(.none, profile: profile(), on: today) == .unavailable([.notChosen]))
    }

    @Test func onlyAdults() {
        // Born in 2008: the eighteenth birthday may still be ahead in December 2026.
        #expect(formula("1.4", profile(born: 2008)) == .unavailable([.notAnAdult]))
        #expect(formula("1.4", profile(born: 2007)).kilocaloriesPerDay != nil)
        #expect(ModeledExpenditure(.manual(kilocalories: 2400), profile: profile(born: 2012), on: today)
            == .unavailable([.notAnAdult]))
        // The same person becomes an adult later, and earlier days keep their answer.
        let person = profile(born: 2008)
        #expect(ModeledExpenditure(.formula(activityFactor: "1.4"), profile: person, on: day("2027-01-01")).kilocaloriesPerDay != nil)
        #expect(ModeledExpenditure(.formula(activityFactor: "1.4"), profile: person, on: day("2026-12-31"))
            == .unavailable([.notAnAdult]))
    }

    @Test func aManualValueNeedsNoFormulaInputs() {
        #expect(ModeledExpenditure(.manual(kilocalories: 2400), profile: BodyProfile(), on: today)
            == .estimate(kilocaloriesPerDay: 2400))
        for typo in [0, -2400, 24, 240_000] as [Rational] {
            #expect(ModeledExpenditure(.manual(kilocalories: typo), profile: BodyProfile(), on: today)
                == .unavailable([.implausibleInput]), "\(typo)")
        }
    }

    @Test func typingMistakesAreNotTurnedIntoCalories() {
        #expect(formula(0, profile()) == .unavailable([.implausibleInput]))
        #expect(formula(14, profile()) == .unavailable([.implausibleInput]))
        #expect(formula("1.4", profile(height: "1.75")) == .unavailable([.implausibleInput]))
        #expect(formula("1.4", profile(weight: 0)) == .unavailable([.implausibleInput]))
        #expect(formula("1.4", profile(born: 199)) == .unavailable([.implausibleInput]))
        #expect(formula("1.4", profile(born: 2050)) == .unavailable([.notAnAdult]))
    }

    @Test func workoutEstimateCountsOnlyTheExtraEnergy() throws {
        // 5 MET for 90 minutes at 80 kg: four net MET.
        let lifting = try #require(WorkoutEstimate(met: 5, kilograms: 80, minutes: 90, source: "Compendium 2024"))
        #expect(lifting.netKilocalories == 480)
        #expect(try #require(WorkoutEstimate(met: 1, kilograms: 80, minutes: 90, source: "x")).netKilocalories == 0)
        #expect(try #require(WorkoutEstimate(met: "0.9", kilograms: 80, minutes: 90, source: "x")).netKilocalories == 0)
        #expect(try #require(WorkoutEstimate(met: "3.5", kilograms: 60, minutes: 20, source: "x")).netKilocalories == 50)
        for (met, kilograms, minutes) in [(0, 80, 90), (5, 0, 90), (5, 80, 0), (5, -80, 90)] as [(Rational, Rational, Rational)] {
            #expect(WorkoutEstimate(met: met, kilograms: kilograms, minutes: minutes, source: "x") == nil)
        }
    }
}
