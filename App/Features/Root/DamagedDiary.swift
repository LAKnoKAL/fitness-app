import SwiftUI

/// The diary file is broken, and trying again will not mend it. Its files can be kept, and the phone gets a diary that
/// works. Nothing is deleted here.
struct DamagedDiaryView: View {
    @Environment(AppModel.self) private var app
    @State private var isAsking = false
    @State private var failure: String?

    var body: some View {
        LabelPage {
            EmptyNote(tr("common.openFailed"), hint: tr("error.damaged"))
            VStack(alignment: .leading, spacing: Space.m) {
                Rule(weight: .heavy)
                Text(tr("damaged.hint")).foregroundStyle(.inkSoft)
                ShareLink(items: app.damagedFiles) { Text(tr("damaged.share")) }
                    .secondaryActionStyle()
                    .accessibilityIdentifier("damaged.share")
                if let failure { Notice(.problem, failure) }
            }
        }
        .bottomAction {
            Button(tr("damaged.startAgain")) { isAsking = true }.accessibilityIdentifier("damaged.startAgain")
        }
        .confirmationDialog(tr("damaged.question"), isPresented: $isAsking, titleVisibility: .visible) {
            Button(tr("damaged.confirm")) {
                Task {
                    do { try await app.startAgain() } catch { failure = UserMessage.text(for: error) }
                }
            }
        } message: {
            Text(tr("damaged.effect"))
        }
    }
}

/// The files of a diary that broke earlier. They hold health data, so they stay only as long as the person wants them.
struct DamagedFilesSection: View {
    @Environment(AppModel.self) private var app
    @State private var isAsking = false
    @State private var failure: String?

    var body: some View {
        if app.changeCount >= 0, !app.damagedFiles.isEmpty {
            Section {
                ShareLink(items: app.damagedFiles) { Label(tr("damaged.share"), systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("damaged.shareOld")
                Button(tr("damaged.remove"), systemImage: "trash", role: .destructive) { isAsking = true }
                    .accessibilityIdentifier("damaged.remove")
                if let failure { Notice(.problem, failure) }
            } header: {
                ListTitle(tr("damaged.title"))
            }
            .rowActionStyle()
            .confirmationDialog(tr("damaged.removeQuestion"), isPresented: $isAsking, titleVisibility: .visible) {
                Button(tr("damaged.removeConfirm"), role: .destructive) {
                    do { try app.removeDamagedFiles() } catch { failure = UserMessage.text(for: error) }
                }
            }
        }
    }
}
