import SwiftUI

struct ShareView: View {
    @Bindable var model: ShareModel
    let done: () -> Void
    let cancel: () -> Void
    @FocusState private var noteIsFocused: Bool

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(tr("share.title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if model.phase != .saved {
                        ToolbarItem(placement: .cancellationAction) { Button(tr("share.cancel"), action: cancel) }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(tr("share.save")) { Task { await model.save() } }
                                .disabled(!model.canSave)
                                .accessibilityIdentifier("share.save")
                        }
                    }
                }
        }
        .labelStyles()
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading, .saving:
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.paper)
        case .failed(let message):
            LabelPage { EmptyNote(tr("share.failed"), hint: message) }
        case .saved:
            LabelPage {
                EmptyNote(tr("share.saved"), hint: tr("share.savedHint")) {
                    Button(tr("share.done"), action: done).primaryActionStyle().accessibilityIdentifier("share.done")
                }
            }
        case .ready:
            LabelPage {
                if let problem = model.problem { problemNote(problem) }
                if !model.pictures.isEmpty { pictures }
                if model.skipped > 0 { FootNote(tr("share.skipped")).accessibilityIdentifier("share.skipped") }
                TextField(tr("share.note"), text: $model.note, prompt: Text(tr("share.note")).foregroundStyle(.inkSoft), axis: .vertical)
                    .lineLimit(2...8)
                    .textFieldStyle(FilledFieldStyle())
                    .focused($noteIsFocused)
                    .accessibilityIdentifier("share.note")
                if model.isTooLong { FootNote(tr("share.tooLong")).accessibilityIdentifier("share.tooLong") }
                FootNote(tr("share.privacy"))
            }
        }
    }

    private var pictures: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            ScrollView(.horizontal) {
                HStack(spacing: Space.s) {
                    ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { index, image in
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 92, height: 120)
                            .clipShape(.rect(cornerRadius: Radius.control))
                            .accessibilityLabel(tr("share.picture") + " \(index + 1)")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func problemNote(_ problem: String) -> some View {
        Label(problem, systemImage: "exclamationmark.triangle")
            .foregroundStyle(Theme.clay)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("share.problem")
    }

    private func tr(_ key: String) -> String { ShareText.tr(key) }
}
