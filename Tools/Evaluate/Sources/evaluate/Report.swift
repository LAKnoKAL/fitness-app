import Foundation
import TrackerDomain

/// Everything as plain text, always with the number of cases behind a figure.
enum Report {
    static func text(_ scores: [(item: Case, score: Score)]) -> String {
        let all = scores.map(\.score).reduce(Score(), +)
        var lines = ["\(all.cases) cases", ""] + summary(all)
        let splits: [(String, (Case) -> String)] = [
            ("language", \.language), ("condition", \.condition), ("source", \.source), ("kind", \.kind.rawValue),
        ]
        for (name, key) in splits {
            let groups = Dictionary(grouping: scores) { key($0.item) }
            lines += ["", "By \(name)"] + groups.sorted { $0.key < $1.key }.map { group, members in
                let sum = members.map(\.score).reduce(Score(), +), values = sum.fields.values.reduce(Tally(), +)
                var line = "  \(pad(group, 14)) \(count(sum.cases, "case")): values right \(share(values.right, of: values.printed))"
                    + ", wrong \(values.wrong), not read \(values.missing), invented \(values.invented)"
                if sum.dishes > 0 { line += "; dishes found \(share(sum.found, of: sum.dishes)), doubled \(sum.doubled)" }
                return line
            }
        }
        if !all.remarks.isEmpty { lines += ["", "What was not right"] + all.remarks.map { "  " + $0 } }
        return lines.joined(separator: "\n")
    }

    private static func summary(_ score: Score) -> [String] {
        var lines = ["Values"]
        for (field, tally) in score.fields.sorted(by: { $0.key < $1.key }) {
            lines.append("  \(pad(field, 18)) right \(share(tally.right, of: tally.printed)), wrong \(share(tally.wrong, of: tally.printed))"
                + ", not read \(share(tally.missing, of: tally.printed)), invented \(tally.invented)")
        }
        lines.append("  \(score.asked) of the values that were not read are asked for in the app")
        lines += ["", "Energy"]
        lines.append("  printed value: " + errors(score.printedEnergy, "kcal"))
        lines.append("  eaten: " + errors(score.eatenEnergy, "kcal"))
        lines.append("  weight eaten: " + errors(score.eatenGrams, "g"))
        if score.eatenWithoutAnswer > 0 { lines.append("  \(score.eatenWithoutAnswer) weighed values without a number from the app") }
        guard score.dishes + score.inventedDishes > 0 else { return lines }
        return lines + [
            "", "Menus",
            "  dishes found \(share(score.found, of: score.dishes)), missed \(score.missed), there twice \(score.doubled), "
                + "invented \(score.inventedDishes)",
            "  wrong marks: sold out \(score.wrongSoldOut), dairy \(score.wrongDairy)",
            "  prices shown as a weight \(score.pricesAsWeights)",
        ]
    }

    /// Mean absolute error, and the same as a part of the true value.
    private static func errors(_ pairs: [EnergyPair], _ unit: String) -> String {
        guard !pairs.isEmpty else { return "no cases" }
        let number = Rational(pairs.count), misses = pairs.map { ($0.shown - $0.actual).magnitude }
        let shares = zip(misses, pairs).map { $0 / $1.actual }.reduce(0, +) / number
        return "off by \((misses.reduce(0, +) / number).text(places: 1)) \(unit) on average, \((shares * 100).text(places: 1)) %, in "
            + count(pairs.count, "case")
    }

    private static func share(_ part: Int, of whole: Int) -> String {
        whole == 0 ? "0 of 0" : "\(part) of \(whole) (\((Rational(part, whole) * 100).text(places: 0)) %)"
    }

    private static func count(_ number: Int, _ word: String) -> String { "\(number) \(word)\(number == 1 ? "" : "s")" }
    private static func pad(_ text: String, _ width: Int) -> String { text.padding(toLength: max(width, text.count), withPad: " ", startingAt: 0) }
}
