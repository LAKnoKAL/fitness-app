import SwiftUI
import TrackerDomain

/// Rows of the data section in Settings: the only copy of the diary, and the way to bring one back.
struct TransferLinks: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        LastArchiveRow()
        NavigationLink(tr("transfer.export")) {
            ExportView(page: ReportPage(scope: .week, day: app.today), format: .archive, isSheet: false)
        }
        .accessibilityIdentifier("transfer.export")
        NavigationLink(tr("transfer.import")) { ImportView() }.accessibilityIdentifier("transfer.import")
    }
}
