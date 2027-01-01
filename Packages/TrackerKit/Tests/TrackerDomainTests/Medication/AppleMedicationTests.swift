import Foundation
import Testing
@testable import TrackerDomain

@Suite struct AppleMedicationTests {
    private func review(
        _ bench: PillBench, _ medications: [AppleMedication], _ doses: [AppleDose] = []
    ) throws -> AppleMedicationReview {
        AppleMedicationReconciler.review(
            medications: medications, doses: doses,
            products: try bench.engine.fetch(MedicationProduct.self).map(\.value),
            schedules: try bench.engine.fetch(ScheduleRevision.self).map(\.value),
            ledger: try bench.ledger("2026-12-19", "2026-12-23"), now: bench.clock.now
        )
    }

    private func apple(
        _ id: String, _ status: AppleDose.Status = .taken, at time: String, planned: String? = nil,
        units: Rational? = 1, medication: String = "apple"
    ) -> AppleDose {
        AppleDose(
            id: id, medicationID: medication, status: status, scheduledAt: planned.map { at("2026-12-21", $0) },
            instant: at("2026-12-21", time), units: units
        )
    }

    /// A product that is already connected to the medication "apple".
    private func linkedProduct(_ bench: PillBench, _ times: [String], units: Rational = 1) throws -> MedicationProduct {
        let product = try bench.product(stock: 20)
        if !times.isEmpty { _ = try bench.schedule(bench.plan(times, units: units), for: product) }
        try bench.apply(try bench.editor.link(product.id, toAppleMedication: "apple"))
        return product
    }

    @Test func similarNamesAreOnlyAQuestion() throws {
        let bench = PillBench("2026-12-21", "12:00")
        let magnesium = try bench.product("Magnesium citrate")
        _ = try bench.product("Вітамін D")
        let medications = [
            AppleMedication(id: "m", name: "Magnesium Citrate 200", hasSchedule: false),
            AppleMedication(id: "x", name: "Ibuprofen", hasSchedule: true),
            AppleMedication(id: "old", name: "Magnesium", hasSchedule: true, isArchived: true),
        ]
        let before = try bench.engine.operations(limit: 100).count
        let first = try review(bench, medications, [apple("1", at: "08:00", medication: "m")])
        #expect(first.possibleLinks == [.init(medication: medications[0], productIDs: [magnesium.id])])
        #expect(first.unmatched == [medications[1]])
        #expect(first.doses.isEmpty, "Doses wait until the person has confirmed the link")
        #expect(first.doubleReminders.isEmpty)
        #expect(try bench.engine.operations(limit: 100).count == before)

        try bench.apply(try bench.editor.link(magnesium.id, toAppleMedication: "m"))
        let second = try review(bench, medications, [apple("1", at: "08:00", medication: "m")])
        #expect(second.possibleLinks.isEmpty)
        #expect(second.doses.map(\.match) == [.new])
    }

    @Test func oneMedicationBelongsToOneProduct() throws {
        let bench = PillBench("2026-12-21", "12:00")
        let product = try bench.product(), other = try bench.product("Інший")
        try bench.apply(try bench.editor.link(product.id, toAppleMedication: "apple"))
        #expect(throws: MedicationError.alreadyLinked(productID: product.id)) {
            _ = try bench.editor.link(other.id, toAppleMedication: "apple")
        }
        #expect(throws: MedicationError.nothingToChange) {
            _ = try bench.editor.link(product.id, toAppleMedication: "apple")
        }
        #expect(throws: MedicationError.nothingToChange) { _ = try bench.editor.declineAppleDose("1", productID: other.id) }
        try bench.apply(try bench.editor.link(product.id, toAppleMedication: nil))
        try bench.apply(try bench.editor.link(other.id, toAppleMedication: "apple"))
        #expect(try bench.engine.find(MedicationProduct.self, other.id)?.value.healthLink?.medicationID == "apple")
    }

    @Test func aWarningWhenBothWouldRemind() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let guess = try bench.product("Aspirin"), quiet = try bench.product("Metformin")
        let linked = try linkedProduct(bench, ["08:00"])
        _ = try bench.schedule(bench.plan(["08:00"]), for: guess)
        _ = try bench.schedule(bench.plan(["08:00"], reminders: false), for: quiet)
        let medications = ["Aspirin", "Metformin"].map { AppleMedication(id: $0, name: $0, hasSchedule: true) }
            + [AppleMedication(id: "apple", name: "Anything", hasSchedule: true)]
        #expect(try review(bench, medications).doubleReminders == [
            .init(productID: guess.id, medicationID: "Aspirin", isLinked: false),
            .init(productID: linked.id, medicationID: "apple", isLinked: true),
        ])
        #expect(try review(bench, [AppleMedication(id: "apple", name: "Anything", hasSchedule: false)])
            .doubleReminders.isEmpty)
        // Apple having a schedule never creates one here.
        #expect(try bench.engine.fetch(ScheduleRevision.self).count == 3)
    }

    @Test func onlyExplicitAnswersAreEvidence() throws {
        let bench = PillBench("2026-12-21", "06:00")
        _ = try linkedProduct(bench, ["08:00"])
        bench.go("2026-12-21", "12:00")
        for status in AppleDose.Status.allCases {
            let doses = try review(bench, [], [apple("1", status, at: "08:00", planned: "08:00")]).doses
            #expect(doses.count == ([.taken, .skipped].contains(status) ? 1 : 0), "\(status)")
        }
        // A skip that answers no plan here says nothing either.
        #expect(try review(bench, [], [apple("1", .skipped, at: "23:00")]).doses.isEmpty)
    }

    /// S13: the same dose is in both places. It is matched, confirmed once and never counted twice.
    @Test func aDoseRecordedInBothPlacesIsLinkedOnce() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try linkedProduct(bench, ["08:00"], units: 2)
        bench.go("2026-12-21", "08:10")
        try bench.apply(try bench.recorder.record(.taken(), for: try bench.dose("2026-12-21", "08:00").id))
        let event = try #require(try bench.events().first)
        let external = apple("a-1", at: "08:12", planned: "08:00", units: 2)

        let proposal = try #require(try review(bench, [], [external]).doses.first)
        #expect(proposal.match == .recorded(doseID: event.id))
        #expect(try bench.events().first?.externalID == nil, "A review must not write")
        try bench.apply(try bench.recorder.confirm(proposal))
        #expect(try bench.recorder.confirm(proposal) == nil)
        #expect(try bench.events().map(\.externalID) == ["a-1"])
        #expect(try bench.stock(product) == 18)
        #expect(try bench.adherence("2026-12-21").combined == AdherenceCounts(taken: 1))
        #expect(try review(bench, [], [external]).doses.isEmpty)
    }

    @Test func anOpenDoseIsAnsweredOnlyAfterConfirmation() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try linkedProduct(bench, ["08:00", "20:00"], units: 2)
        bench.go("2026-12-21", "21:00")
        let doses = try bench.doses("2026-12-21")
        let review = try review(bench, [], [
            apple("late", at: "20:40", units: nil), apple("skip", .skipped, at: "09:00", planned: "08:00"),
        ])
        #expect(review.doses.map(\.id) == ["skip", "late"], "Oldest first")
        #expect(review.doses.map(\.match) == [.planned(occurrenceID: doses[0].id), .planned(occurrenceID: doses[1].id)])
        #expect(try bench.events().isEmpty && bench.stock(product) == 20)

        try bench.apply(try bench.recorder.confirm(review.doses[0]))
        // Apple did not say how many, so the person has to.
        #expect(throws: DoseError.amountNotPositive) { _ = try bench.recorder.confirm(review.doses[1]) }
        try bench.apply(try bench.recorder.confirm(review.doses[1], units: 1))
        #expect(try bench.adherence("2026-12-21").combined == AdherenceCounts(partial: 1, skipped: 1))
        #expect(try bench.stock(product) == 19)
        let taken = try #require(try bench.events().last)
        #expect(taken.source == .appleHealth && taken.externalID == "late" && taken.instant == at("2026-12-21", "20:40"))
        #expect(try bench.recorder.confirm(review.doses[1], units: 1) == nil)
        #expect(try bench.stock(product) == 19)
    }

    /// An extra tablet at 08:20 is closer in time, but Apple says its dose was the one planned for 08:00.
    @Test func anEqualPlanWinsOverACloserTime() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try linkedProduct(bench, ["08:00"])
        bench.go("2026-12-21", "12:00")
        try bench.apply(try bench.recorder.recordAsNeeded(
            product.id, units: 1, at: at("2026-12-21", "08:20"), operationID: UUID()
        ))
        let planned = try bench.dose("2026-12-21", "08:00")
        let same = apple("same", at: "08:25", planned: "08:00")
        #expect(try review(bench, [], [same]).doses.map(\.match) == [.planned(occurrenceID: planned.id)])
        // Taken eleven hours late, it is still that dose.
        bench.go("2026-12-21", "20:00")
        let late = apple("late", at: "19:00", planned: "08:00")
        #expect(try review(bench, [], [late]).doses.map(\.match) == [.planned(occurrenceID: planned.id)])
        try bench.apply(try bench.recorder.record(.taken(), for: planned.id, at: at("2026-12-21", "09:30")))
        let event = try #require(try bench.events().last)
        #expect(try review(bench, [], [same]).doses.map(\.match) == [.recorded(doseID: event.id)])

        try bench.apply(try bench.editor.archive(product.id))
        #expect(try review(bench, [], [same]).doses.isEmpty)
    }

    /// dose-2. "In the morning" is stored as 08:00, whenever that was. Offered as a second intake, the dose of Apple Health
    /// would count twice or answer the dose of midday.
    @Test func aDoseRecordedByPartOfTheDayIsRecognised() throws {
        func match(_ planned: [String], recorded part: DosePart, at stored: String, apple time: String) throws -> (AppleMedicationReview.ProposedDose.Match?, UUID?, [Occurrence]) {
            let bench = PillBench("2026-12-21", "06:00")
            _ = try linkedProduct(bench, planned)
            bench.go("2026-12-21", "21:00")
            let dose = try bench.dose("2026-12-21", planned[0])
            try bench.apply(try bench.recorder.record(.taken(), for: dose.id, at: at("2026-12-21", stored), part: part))
            return (try review(bench, [], [apple("a", at: time)]).doses.first?.match, try bench.events().first?.id, try bench.doses("2026-12-21"))
        }
        let morning = try match(["08:00", "13:00"], recorded: .morning, at: "08:00", apple: "09:15")
        #expect(morning.0 == morning.1.map { .recorded(doseID: $0) })
        let evening = try match(["19:00"], recorded: .evening, at: "19:00", apple: "20:30")
        #expect(evening.0 == evening.1.map { .recorded(doseID: $0) })
        // Closer to midday, it is the open dose of midday.
        let midday = try match(["08:00", "13:00"], recorded: .morning, at: "08:00", apple: "11:45")
        #expect(midday.0 == .planned(occurrenceID: midday.2[1].id))
    }

    @Test func twoDosesAnHourApartStayTwo() throws {
        let bench = PillBench("2026-12-21", "06:00")
        let product = try linkedProduct(bench, [])
        bench.go("2026-12-21", "10:00")
        try bench.apply(try bench.recorder.recordAsNeeded(
            product.id, units: 1, at: at("2026-12-21", "09:00"), operationID: UUID()
        ))
        let event = try #require(try bench.events().first)
        // Both lie within an hour of the recorded one. Only the closer one can be the same dose.
        let review = try review(bench, [], [apple("far", at: "08:10"), apple("near", at: "09:05")])
        #expect(review.doses.map(\.match) == [.new, .recorded(doseID: event.id)])
        #expect(try self.review(bench, [], [apple("early", at: "06:30")]).doses.map(\.match) == [.new])

        let form = UUID()
        let import1 = try #require(try bench.recorder.confirm(review.doses[0], operationID: form))
        try bench.apply(import1)
        #expect(throws: DoseError.alreadyLinked(try #require(try bench.events().first).id)) {
            _ = try bench.recorder.confirm(review.doses[0], operationID: UUID())
        }
        #expect(try bench.stock(product) == 18)
        try bench.engine.undo(form)
        #expect(try bench.stock(product) == 19)
        #expect(try self.review(bench, [], [apple("far", at: "08:10")]).doses.count == 1)
        // Left out once, never proposed again.
        try bench.apply(try bench.editor.declineAppleDose("far", productID: product.id))
        #expect(try self.review(bench, [], [apple("far", at: "08:10")]).doses.isEmpty)
    }

    /// Whatever arrives, each local dose is offered at most once and nothing recorded is offered as open.
    @Test func proposalsAreAlwaysOneToOne() throws {
        var random = PillBench.Random(seed: 7)
        for _ in 0..<40 {
            let bench = PillBench("2026-12-21", "05:00")
            _ = try linkedProduct(bench, ["06:00", "08:00", "10:00", "12:00"])
            bench.go("2026-12-21", "14:00")
            for dose in try bench.doses("2026-12-21") where Bool.random(using: &random) {
                let answer: DoseAnswer = Bool.random(using: &random) ? .taken() : .skipped
                try bench.apply(try bench.recorder.record(answer, for: dose.id, at: dose.instant))
            }
            let doses = (0..<Int.random(in: 0...8, using: &random)).map { index in
                apple("\(index)", Bool.random(using: &random) ? .taken : .skipped,
                      at: "\(Int.random(in: 10...13, using: &random)):\(Int.random(in: 10...59, using: &random))")
            }
            let proposals = try review(bench, [], doses).doses
            let targets = proposals.compactMap { proposal -> UUID? in
                switch proposal.match {
                case .recorded(let id), .planned(let id): id
                case .new: nil
                }
            }
            #expect(Set(targets).count == targets.count)
            #expect(Set(proposals.map(\.id)).count == proposals.count)
            let events = Dictionary(uniqueKeysWithValues: try bench.events().map { ($0.id, $0) })
            for proposal in proposals {
                switch proposal.match {
                case .recorded(let id):
                    #expect(events[id]?.status.isIntake == (proposal.dose.status == .taken))
                case .planned(let id):
                    #expect(try bench.engine.find(Occurrence.self, id)?.value.isOpen == true)
                case .new:
                    #expect(proposal.dose.status == .taken)
                }
            }
        }
    }
}
