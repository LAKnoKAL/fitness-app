import SwiftUI
import TrackerDomain

/// A few words kept with a day, such as "свято, кількості приблизні". They change no number.
struct DayNote: View {
    @Environment(AppModel.self) private var app
    let day: LocalDate
    /// Offers to write one. Where a day is only looked at, an empty note takes no room.
    var isEditable = true
    @State private var note: String?
    @State private var isWriting = false

    var body: some View {
        Group {
            if isEditable {
                Button { isWriting = true } label: {
                    LabelRow(name: tr("today.note"), value: "", detail: note ?? tr("today.noteHint"), opens: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("day.note")
            } else if let note {
                LabelSection(tr("today.note")) { Text(note) }.accessibilityIdentifier("day.note")
            } else {
                // Something has to be there for the loading to start.
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .sheet(isPresented: $isWriting) { DayNoteSheet(day: day, text: note ?? "").labelStyles() }
        .reloads(for: day, in: app) {
            let id = DayReview.id(for: day)
            note = try? await app.load { try $0.find(DayReview.self, id)?.value.note }
        }
    }
}

private struct DayNoteSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// The day it was opened for. At midnight the screen behind it moves on, and these words stay with the old day.
    @State var day: LocalDate
    @State var text: String
    @State private var failure: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            LabelList {
                ListSection(app.display.dayTitle(day, today: app.today).capitalizedFirst) {
                    TextField(tr("today.note"), text: $text, prompt: Text(tr("today.noteHint")).foregroundStyle(.inkSoft), axis: .vertical)
                        .lineLimit(4...12)
                        .focused($isFocused)
                        .accessibilityIdentifier("day.noteText")
                }
                if let failure { Notice(.problem, failure) }
            }
            .navigationTitle(tr("today.note"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    TaskButton(tr("common.save")) { await save() }.accessibilityIdentifier("day.noteSave")
                }
            }
        }
        .onAppear { isFocused = true }
        .presentationDetents([.medium, .large])
    }

    private func save() async {
        let day = day, trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines), note = trimmed.isEmpty ? nil : trimmed
        do {
            try await app.update { store in
                var transaction = DiaryTransaction(action: .reviewDay)
                if let current = try store.find(DayReview.self, DayReview.id(for: day)) {
                    guard current.value.note != note else { return nil }
                    var review = current.value
                    review.note = note
                    try transaction.update(review, expecting: current.revision)
                } else {
                    guard note != nil else { return nil }
                    try transaction.create(DayReview(date: day, intakeComplete: false, note: note))
                }
                return transaction
            }
            dismiss()
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}
