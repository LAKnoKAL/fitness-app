import SwiftUI
import TrackerDomain

/// Shows one reply. Everything that changes the diary ends in one named button.
struct ReplyBlock: View {
    @Environment(AppModel.self) private var app
    let reply: ConversationModel.Reply
    let turn: ConversationModel.Turn
    let model: ConversationModel
    let close: () -> Void

    @ViewBuilder var body: some View {
        if let notes = turn.notes { AnalysisNotesBlock(notes: notes) }
        if !turn.unused.isEmpty { UnusedWords(words: turn.unused) }
        content
    }

    @ViewBuilder private var content: some View {
        switch reply {
        case .entries(let reviews):
            // With several meals in one sentence each is confirmed on its own.
            ForEach(reviews) { review in
                if review.composer.original?.value.state == .planned, !review.composer.savesAsPlan { Notice(.info, tr("assistant.fromPlan")) }
                if !review.leftOut.isEmpty { LeftOutNotice(foods: review.leftOut) }
                MealReviewBlock(review: review, pictureIDs: turn.pictures.map(\.id)) { Task { await model.settle(turn, in: app) } }
            }
        case .label(let label):
            LabelBlock(review: label) {
                Task { await model.settle(turn, in: app) }
            } onKept: { summary, operationID in
                Task {
                    await model.settle(turn, summary, operationIDs: operationID.map { [$0] } ?? [], in: app)
                    if let draftID = turn.draftID { await app.drafts.discard(draftID, in: app) }
                }
            } onChecked: {
                await model.labelChanged(turn, in: app)
            } onCorrect: {
                model.correct(turn)
            } readAgain: { mode in
                Task { await model.ask(turn, as: mode, in: app) }
            }
        case .order(let order):
            OrderBlock(review: order) { Task { await model.settle(turn, in: app) } }
        case .plate:
            EmptyNote(tr("assistant.plate"), hint: tr("assistant.plateHint")) {
                FlowLayout(spacing: Space.s) {
                    Button(tr("assistant.isLabel")) { Task { await model.ask(turn, as: .label, in: app) } }
                        .accessibilityIdentifier("assistant.isLabel")
                    Button(tr("assistant.isMenu")) { Task { await model.ask(turn, as: .menu, in: app) } }
                        .accessibilityIdentifier("assistant.isMenu")
                }
                .compactActionStyle()
            }
        case .unknownBarcode(let barcode):
            UnknownBarcodeBlock(barcode: barcode, hasFailed: turn.analysisProblem != nil) { Task { await model.lookAgain(turn, barcode, in: app) } }
        case .saveFirst:
            EmptyNote(tr("assistant.saveFirst"), hint: tr("assistant.saveFirstHint"))
        case .moved:
            EmptyView()
        case .change(let proposal):
            ChangeBlock(proposal: proposal, operationID: turn.message.operationID) {
                try await model.confirm(turn, in: app)
            } onRepeat: { componentID, isMore in
                model.answerRepeat(componentID, isMore: isMore, of: turn)
            }
        case .question(let question):
            QuestionBlock(question: question) { option in Task { await model.answer(option, of: turn, in: app) } }
        case .weight(let kilograms, let instant):
            WeightBlock(kilograms: kilograms, instant: instant, operationID: turn.message.operationID) { summary in
                Task { await model.settle(turn, summary, operationIDs: [turn.message.operationID], in: app) }
            }
        case .daySummary(let day):
            DaySummaryBlock(day: day)
        case .needsMenu:
            MealIdeasBlock(words: turn.message.text) { model.take($0, for: turn, in: app) } rest: { hasIdeas in
                if hasIdeas {
                    // The ideas answer what was asked. This is only another way.
                    LabelSection(tr("assistant.orMenu")) {
                        Text(tr("assistant.needsMenuHint")).foregroundStyle(.inkSoft).padding(.bottom, Space.s)
                        sources
                    }
                } else {
                    EmptyNote(tr("assistant.needsMenu"), hint: tr("assistant.needsMenuHint")) { sources }
                }
            }
        case .needsPicture:
            EmptyNote(tr("assistant.needsPicture"), hint: tr("assistant.needsPictureHint")) { sources }
        case .medicine:
            EmptyNote(tr("assistant.medicine"), hint: tr("assistant.medicineHint")) {
                Button(tr("assistant.openPills")) {
                    close()
                    app.router.show(.pills)
                }
                .secondaryActionStyle()
            }
        case .nothing(let reason):
            NothingBlock(reason: reason) { Task { await model.ask(turn, as: .log, in: app) } }
        case .failed(let message):
            Notice(.problem, message, actionTitle: tr("common.retry")) {
                Task { await model.retry(turn, in: app) }
            }
        }
    }

    private var sources: some View { ConversationSources(model: model, layout: .rows) }
}

/// Neither the library nor earlier entries know this code. The label always helps, a server only with permission.
private struct UnknownBarcodeBlock: View {
    @Environment(AppModel.self) private var app
    let barcode: String
    /// The server was asked and did not answer, so nobody knows yet whether it has the code.
    let hasFailed: Bool
    let lookAgain: () -> Void
    @State private var asked: String?

    var body: some View {
        let search = app.cloud.search(.products, in: app), wasSearched = search == .allowed && !hasFailed
        EmptyNote(tr("assistant.unknownBarcode"), hint: tr(wasSearched ? "assistant.unknownBarcodeAnywhere" : "assistant.unknownBarcodeHint")) {
            if hasFailed {
                Button(tr("assistant.lookAgain"), action: lookAgain)
                    .secondaryActionStyle()
                    .accessibilityIdentifier("assistant.lookAgain")
            } else if search == .needsConsent {
                Button(tr("lookup.products")) { asked = barcode }
                    .secondaryActionStyle()
                    .accessibilityIdentifier("assistant.lookUpBarcode")
            }
        }
        .asksForLookup(of: $asked) { _ in lookAgain() }
    }
}

/// The assistant's question about its own answer, and what does not add up in it. The entry below can be corrected.
private struct AnalysisNotesBlock: View {
    @Environment(AppModel.self) private var app
    let notes: AnalysisNotes

    var body: some View {
        if let question = notes.question {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(tr("assistant.modelAsks", question)).fontWeight(.semibold)
                FootNote(tr("assistant.modelAsksHint"))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("assistant.modelAsks")
        }
        ForEach(notes.concerns, id: \.self) { concern in
            Notice(.caution, concern.food.map { $0 + ": " + text(concern.kind) } ?? text(concern.kind).capitalizedFirst)
        }
    }

    private func text(_ kind: AnalysisNotes.Concern.Kind) -> String {
        switch kind {
        case .label(let warning): WarningText.text(for: warning, display: app.display)
        case .answer(let code): tr("assistant.check.\(code.rawValue)")
        case .nothingToCorrect: tr("assistant.check.nothingToCorrect")
        }
    }
}

/// Nothing the person says is dropped in silence.
private struct UnusedWords: View {
    let words: [String]

    var body: some View {
        Notice(.info, tr("assistant.unused", words.map { "«" + $0 + "»" }.joined(separator: ", ")))
            .accessibilityIdentifier("assistant.unused")
    }
}

private struct LeftOutNotice: View {
    let foods: [MealComponent]

    var body: some View { Notice(.info, tr("assistant.leftOut", foods.map(\.food.name).joined(separator: ", "))) }
}

/// An exact change to something already in the diary, with the day before and after.
private struct ChangeBlock: View {
    @Environment(AppModel.self) private var app
    let proposal: ChangeProposal
    let operationID: UUID
    let onSave: () async throws -> Void
    /// The same food as before, or more of it.
    let onRepeat: (UUID, Bool) -> Void
    @State private var preview: ChangePreview?
    @State private var problem: String?
    @State private var isSaving = false

    var body: some View {
        LabelSection(tr("entry.changes")) {
            if let preview {
                ForEach(Array(preview.meals.enumerated()), id: \.offset) { index, change in
                    if index > 0 { Rule() }
                    MealChangeRow(change: change)
                }
                if !preview.products.isEmpty { FootNote(tr("entry.remembered")).padding(.bottom, Space.m) }
                if !proposal.leftOut.isEmpty { LeftOutNotice(foods: proposal.leftOut).padding(.bottom, Space.m) }
                if !proposal.unused.isEmpty { UnusedWords(words: proposal.unused).padding(.bottom, Space.m) }
                ForEach(proposal.possibleRepeats) { food in
                    Rule()
                    repeated(food)
                }
                Rule()
                ForEach(preview.days) { ImpactRow(impact: $0) }
                if preview.overReserved.isPositive {
                    Notice(.caution, tr("entry.overReserved", app.display.percent(preview.overReserved)))
                }
                Button(tr("entry.saveChanges")) { Task { await save() } }
                    .primaryActionStyle()
                    // Twice the same bread is counted only when the person says so.
                    .disabled(isSaving || !proposal.possibleRepeats.isEmpty)
                    .padding(.top, Space.s)
                    .accessibilityIdentifier("assistant.saveChange")
            }
            if let problem { Notice(.problem, problem) }
        }
        .task(id: app.changeCount) { await prepare() }
        .onChange(of: proposal) { Task { await prepare() } }
    }

    /// "Ask if the two slices of bread are the same as lunch before counting twice."
    private func repeated(_ food: MealComponent) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(tr("assistant.ask.repeat", food.food.name, app.display.portion(food))).fontWeight(.semibold)
            FlowLayout(spacing: Space.s) {
                Button(tr("assistant.repeat.same")) { onRepeat(food.id, false) }.accessibilityIdentifier("assistant.repeat.same")
                Button(tr("assistant.repeat.more")) { onRepeat(food.id, true) }.accessibilityIdentifier("assistant.repeat.more")
            }
            .buttonStyle(ChoiceButtonStyle(isChosen: false))
        }
        .padding(.vertical, Space.m)
    }

    private func prepare() async {
        guard !isSaving else { return }
        do {
            preview = try await app.preview { [proposal, operationID] in
                try proposal.command.preview(with: $0, operationID: operationID)
            }
            problem = nil
        } catch {
            preview = nil
            problem = UserMessage.text(for: error)
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await onSave()
        } catch {
            problem = UserMessage.text(for: error)
        }
    }
}

/// One short question. Each answer is a full row, so it can be read before it is tapped.
private struct QuestionBlock: View {
    @Environment(AppModel.self) private var app
    let question: ConversationQuestion
    let onAnswer: (ConversationQuestion.Option) -> Void

    var body: some View {
        LabelSection(title) {
            ForEach(question.options) { option in
                if option.id != question.options.first?.id { Rule() }
                Button { onAnswer(option) } label: { row(option.label) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("assistant.answer")
            }
        }
    }

    private var title: String {
        switch question.topic {
        case .day: tr("assistant.ask.day")
        case .entry: tr("assistant.ask.entry")
        case .component: tr("assistant.ask.component")
        case .amountScope(let amount): tr("assistant.ask.amountScope", app.display.quantity(amount))
        case .liquid(let powder): tr("assistant.ask.liquid", powder)
        case .leftover(let food): tr("assistant.ask.leftover", food)
        }
    }

    private func row(_ label: ConversationQuestion.Label) -> LabelRow {
        switch label {
        case .day(let day):
            LabelRow(name: app.display.dayTitle(day, today: app.today), value: app.display.dayText(day), opens: true)
        case .entry(let meal):
            LabelRow(
                name: meal.displayName, value: app.display.total(.energy, meal.totals[.energy]),
                detail: app.display.dayTitle(app.calendar.localDate(of: meal.instant), today: app.today) + ", "
                    + tr("meal.\(meal.slot.rawValue)").lowercased(),
                opens: true
            )
        case .component(let component):
            LabelRow(
                name: component.food.name, value: app.display.energy(component.contribution?[.energy]?.value),
                detail: app.display.portion(component), opens: true
            )
        case .whole: LabelRow(name: tr("assistant.scope.whole"), value: "", opens: true)
        case .portion(let share): LabelRow(name: tr("assistant.scope.portion", app.display.fraction(share)), value: "", opens: true)
        case .share(let share):
            LabelRow(name: share == 1 ? tr("assistant.leftover.all") : app.display.fraction(share), value: "", opens: true)
        case .water: LabelRow(name: tr("assistant.liquid.water"), value: "", opens: true)
        case .liquid(let food): LabelRow(name: food.name, value: "", detail: food.brand, opens: true)
        case .otherLiquid: LabelRow(name: tr("assistant.liquid.other"), value: "", opens: true)
        }
    }
}

private struct WeightBlock: View {
    @Environment(AppModel.self) private var app
    let kilograms: Rational
    let instant: Date
    let operationID: UUID
    let onSaved: (String) -> Void
    @State private var problem: String?

    var body: some View {
        LabelSection(tr("weight.title")) {
            LabelRow(
                name: app.display.dayTitle(app.calendar.localDate(of: instant), today: app.today),
                value: app.display.bodyWeight(kilograms)
            )
            if let problem { Notice(.problem, problem) }
            Button(tr("weight.log")) { Task { await save() } }
                .primaryActionStyle()
                .accessibilityIdentifier("assistant.saveWeight")
        }
    }

    private func save() async {
        let entry = WeightEntry(
            id: StableID.make("conversation-weight", operationID.uuidString), kilograms: kilograms, instant: instant,
            zoneID: app.zoneID
        )
        let subject = app.display.bodyWeight(kilograms), operationID = operationID
        do {
            try await app.update { _ in
                var transaction = DiaryTransaction(operationID: operationID, action: .logWeight, subject: subject)
                try transaction.create(entry)
                return transaction
            }
            onSaved(tr("operation.logWeight") + ": " + subject)
        } catch {
            problem = UserMessage.text(for: error)
        }
    }
}

/// "Скільки калорій залишилось?"
private struct DaySummaryBlock: View {
    @Environment(AppModel.self) private var app
    let day: LocalDate
    @State private var overview: DayOverview?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let overview {
                Text(app.display.dayTitle(day, today: app.today)).foregroundStyle(.inkSoft).padding(.bottom, Space.xs)
                BudgetLabel(overview: overview, opensContributors: false)
            } else {
                ProgressView().accessibilityLabel(tr("assistant.working"))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.day")
        .task(id: app.changeCount) {
            let day = day, calendar = app.calendar, now = app.clock.now
            overview = try? await app.load { try DayOverview.load(day, calendar: calendar, now: now, from: $0) }
        }
    }
}

private struct NothingBlock: View {
    let reason: ConversationReply.Reason
    let logInstead: () -> Void

    var body: some View {
        switch reason {
        case .notUnderstood:
            EmptyNote(tr("assistant.notUnderstood"), hint: tr("assistant.notUnderstoodHint"))
        case .notFound(let name):
            EmptyNote(tr("assistant.notFound", name), hint: tr("assistant.notFoundHint")) {
                Button(tr("assistant.logInstead"), action: logInstead).secondaryActionStyle()
                    .accessibilityIdentifier("assistant.logInstead")
            }
        case .batchFinished(let name):
            EmptyNote(tr("assistant.batchFinished", name), hint: tr("assistant.batchFinishedHint")) {
                Button(tr("assistant.logInstead"), action: logInstead).secondaryActionStyle()
            }
        case .unchanged(let name):
            EmptyNote(tr("assistant.unchanged", name), hint: tr("assistant.unchangedHint"))
        }
    }
}
