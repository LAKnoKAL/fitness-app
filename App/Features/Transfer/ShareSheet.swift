import SwiftUI
import UIKit

/// Files ready to be handed over.
struct SharedFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// The system share sheet. Reports whether the files went anywhere.
struct ShareSheet: UIViewControllerRepresentable {
    let files: SharedFiles
    let onFinish: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: files.urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { activity, isDone, _, _ in
            // Closing the menu of one app leads back to the share sheet, which is still in use then.
            if activity == nil || isDone { onFinish(isDone) }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
