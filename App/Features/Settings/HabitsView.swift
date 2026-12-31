import SwiftUI
import TrackerDomain

/// What the app has learned from confirmed entries. Everything is on this phone, and each line can be forgotten.
struct HabitsView: View {
    @Environment(AppModel.self) private var app
    @State private var habits: [Versioned<FoodHabit>] = []
    @State private var isForgettingAll = false
    @State private var failure: String?

    var body: some View {
        LabelList {
            if let failure { Notice(.problem, failure) }
            if habits.isEmpty {
                EmptyNote(tr("habits.empty"), hint: tr("habits.emptyHint")) { EmptyView() }
            } else {
                Section {
                    ForEach(habits, id: \.id) { habit in
                        LabelRow(
                            name: "«" + habit.value.spelling + "»", value: habit.value.usualQuantity.map(app.display.quantity) ?? "",
                            detail: detail(habit.value)
                        )
                        .accessibilityIdentifier("habits.row")
                    }
                    .onDelete { offsets in forget(offsets.map { habits[$0] }) }
                } footer: {
                    FootNote(tr("habits.hint"))
                }
                Section {
                    Button(tr("habits.forgetAll"), role: .destructive) { isForgettingAll = true }
                        .rowActionStyle()
                        .accessibilityIdentifier("habits.forgetAll")
                }
            }
        }
        .navigationTitle(tr("habits.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !habits.isEmpty { EditButton() } }
        .confirmationDialog(tr("habits.forgetAllQuestion"), isPresented: $isForgettingAll, titleVisibility: .visible) {
            Button(tr("habits.forgetAll"), role: .destructive) { forget(habits) }
        }
        .reloads(for: 0, in: app, load)
    }

    private func detail(_ habit: FoodHabit) -> String {
        [habit.food.name + (habit.food.brand.map { ", " + $0 } ?? ""),
         tr(habit.isRecurring ? "habits.confirmed" : "habits.once", habit.timesConfirmed)].joined(separator: " · ")
    }

    private func load() async {
        habits = (try? await app.load { store in
            try store.fetch(FoodHabit.self, .all).sorted { $0.value.lastConfirmed > $1.value.lastConfirmed }
        }) ?? []
    }

    private func forget(_ gone: [Versioned<FoodHabit>]) {
        Task {
            do {
                _ = try await app.update { _ in
                    var transaction = DiaryTransaction(action: .forgetHabit, subject: gone.count == 1 ? gone[0].value.spelling : nil)
                    for habit in gone { try transaction.delete(habit) }
                    return transaction
                }
                failure = nil
            } catch {
                failure = UserMessage.text(for: error)
            }
        }
    }
}
