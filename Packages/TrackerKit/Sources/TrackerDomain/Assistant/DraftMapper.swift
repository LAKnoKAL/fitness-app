import Foundation

/// Turns a checked answer into proposals the person can edit. Decides nothing about the diary.
public enum DraftMapper {
    public static func proposals(from validated: ValidatedFoodDraft) -> DraftProposals {
        let draft = validated.draft
        var issues = validated.warnings
        let note = validated.expectation.note.map(TextAmounts.init)
        let items = draft.candidates.map { candidate in
            proposal(for: candidate, in: validated, note: note) {
                issues.append(FoodDraftIssue($0, candidate.candidateID))
            }
        }
        return DraftProposals(
            items: items, assistantQuestion: items.contains { $0.missing != nil } ? nil : draft.question,
            remarks: draft.warnings, issues: issues
        )
    }

    private static func proposal(
        for candidate: FoodDraft.Candidate, in validated: ValidatedFoodDraft, note: TextAmounts?,
        report: (FoodDraftIssue.Code) -> Void
    ) -> DraftProposal {
        // Identities come from the request, never from the text of the answer alone, so the same answer mapped
        // twice gives the same components and an answer can never point at a saved record.
        let requestID = validated.expectation.requestID
        let id = StableID.make("draft-proposal", requestID, candidate.candidateID)
        let (food, labelWarnings) = composition(
            of: candidate, id: StableID.make("draft-food", requestID, candidate.candidateID)
        )

        let source = QuantityEvidence.Source(rawValue: candidate.portion.source.rawValue) ?? .unknown
        let evidence = QuantityEvidence(source)
        func portion(_ quantity: EnteredQuantity?) -> Portion {
            quantity.map { Portion($0, evidence: evidence, for: food) } ?? .unknown(for: food)
        }
        let amount: Amount = if candidate.availability == .soldOut {
            .soldOut
        } else if validated.expectation.mode == .menu {
            .offered
        } else {
            amount(of: candidate, scanning: validated.expectation.mode == .label, note: note, report: report)
        }
        let (intent, counted): (DraftProposal.Intent, Portion?) = switch amount {
        case .eaten(let quantity): (.eaten, portion(quantity))
        case .planned(let quantity): (.planned, portion(quantity))
        case .notEaten: (.notEaten, nil)
        case .offered: (.option, nil)
        case .soldOut: (.soldOut, nil)
        }

        return DraftProposal(
            id: id, intent: intent, food: food,
            component: counted.map {
                MealComponent(id: id, food: food, portion: $0, assumptions: candidate.assumptions)
            },
            offer: quantity(of: candidate).map {
                DraftProposal.Offer(quantity: $0, meaning: candidate.portionMeaning, evidence: evidence)
            },
            price: candidate.price.map { DraftProposal.Price(amount: $0, currency: candidate.currency) },
            evidence: candidate.observations.map { DraftProposal.Evidence(inputID: $0.inputID, text: $0.evidence) },
            assumptions: candidate.assumptions, labelWarnings: labelWarnings
        )
    }

    // MARK: Amount

    private enum Amount {
        /// `nil` when it was eaten but nobody said how much.
        case eaten(EnteredQuantity?)
        case planned(EnteredQuantity?)
        case notEaten
        case offered
        case soldOut
    }

    /// Only an amount somebody ate counts. What a pack holds or a plate carries is an offer, not intake.
    private static func amount(
        of candidate: FoodDraft.Candidate, scanning isLabelScan: Bool, note: TextAmounts?,
        report: (FoodDraftIssue.Code) -> Void
    ) -> Amount {
        // Logging from a menu lists the other dishes too. Without a word about eating it, a dish is an option.
        let unstated: Amount = candidate.role == .menuOption ? .offered : .eaten(nil)
        let share = candidate.consumedFraction
        if share?.isZero == true {
            return candidate.portionMeaning == .planned ? .planned(quantity(of: candidate)) : .notEaten
        }
        guard var quantity = quantity(of: candidate) else {
            return switch candidate.portionMeaning {
            case .planned: .planned(nil)
            case .consumed: .eaten(nil)
            case .served, .packageNet, .unknown: unstated
            }
        }
        // The note can back a whole pack or plate: "всю порцію", or the same weight as on the label.
        let saysAll = note.map { $0.saysWhole || $0.weights.contains(quantity.value) } ?? false
        let isStated: Bool
        switch candidate.portionMeaning {
        case .planned: isStated = true
        case .served, .packageNet, .unknown:
            guard let share else { return unstated }
            // A model with nothing to go on still fills in a number, most often 1.
            isStated = share == 1 ? saysAll : note?.isAboutAmount ?? false
        case .consumed:
            isStated = switch candidate.portion.source {
            case .user: true
            // Print says how much there is, never how much was eaten.
            case .label, .menu: saysAll
            case .visualEstimate, .unknown: !isLabelScan
            }
        }
        guard isStated else {
            report(.notStated)
            return unstated
        }
        if let share {
            if let exact = note?.exactFraction(near: share) {
                quantity.fraction = exact
            } else {
                // Kept as the decimal it is. Calling 0.6667 two thirds would claim words nobody said.
                if share != 1 { report(.fractionNotInNote) }
                quantity.fraction = share
            }
        }
        // A part of a plan is still a plan: "решту доп'ю завтра" is not eaten yet.
        return candidate.portionMeaning == .planned ? .planned(quantity) : .eaten(quantity)
    }

    private static func quantity(of candidate: FoodDraft.Candidate) -> EnteredQuantity? {
        guard let value = candidate.portion.value, value.isPositive,
              let unit = MeasureUnit(rawValue: candidate.portion.unit.rawValue) else { return nil }
        return EnteredQuantity(
            value, unit, low: candidate.portion.low, high: candidate.portion.high, state: candidate.portion.state
        )
    }

    // MARK: Composition

    private static func composition(
        of candidate: FoodDraft.Candidate, id: UUID
    ) -> (food: FoodSnapshot, warnings: [LabelWarning]) {
        var food = FoodSnapshot(
            id: id, name: candidate.name, nutrients: NutrientVector(), packaging: packaging(of: candidate),
            dairy: DairyStatus(rawValue: candidate.dairy.rawValue) ?? .unknown, energyOrigin: .unknown,
            source: FoodSource(kind: .estimate, version: FoodExtraction.version)
        )
        // Weighed amounts first: they need no serving size to be useful.
        let order: [FoodDraft.BasisUnit] = [.g, .ml, .serving, .piece, .package]
        let readable = order.lazy.compactMap { unit in
            candidate.facts.first { $0.basisUnit == unit && $0.basis != nil && $0.hasValues }
        }.first
        guard let column = readable, let basis = column.basis else { return (food, []) }

        let facts = column.values.compactMap(LabelFact.init)
        let label = LabelNormalizer.normalize(facts, basis: basis)
        food.basis = basis
        food.nutrients = label.nutrients
        food.energyOrigin = label.energyOrigin
        food.originalFacts = facts
        food.state = .asSold
        food.source.kind = candidate.role == .menuOption ? .restaurant : .label
        return (food, label.warnings)
    }

    private static func packaging(of candidate: FoodDraft.Candidate) -> Packaging {
        var packaging = Packaging(
            netWeight: candidate.packageNetGrams, pieces: candidate.piecesPerPackage,
            servingSize: candidate.facts.compactMap(\.servingGrams).first.map { Measure($0, .gram) }
        )
        guard candidate.portionMeaning == .packageNet, let value = candidate.portion.value, value.isPositive else {
            return packaging
        }
        switch candidate.portion.unit {
        case .g where candidate.portion.state == .drained: packaging.drainedWeight = value
        case .g: packaging.netWeight = packaging.netWeight ?? value
        case .ml: packaging.netVolume = value
        case .piece: packaging.pieces = packaging.pieces ?? value
        case .serving: packaging.servings = value
        case .package, .tbsp, .tsp, .scoop, .fractionOfBatch, .unknown: break
        }
        return packaging
    }
}

extension LabelFact {
    /// `nil` when the value or its unit was not readable: a bare number is not an amount.
    init?(_ fact: FoodDraft.Fact) {
        guard let value = fact.value, let unit = NutrientUnit(rawValue: fact.unit.rawValue) else { return nil }
        self.init(
            NutrientID(draftName: fact.nutrient), value, unit,
            // An unreadable "<" could hide a much smaller value, so the number is treated as approximate.
            qualifier: NutrientAmount.Qualifier(rawValue: fact.qualifier.rawValue) ?? .approximate,
            visibleText: fact.visibleText
        )
    }
}
