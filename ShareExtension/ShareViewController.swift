import SwiftUI
import TrackerInbox
import UIKit
import UniformTypeIdentifiers

/// Receives pictures and text from the share sheet and leaves them in the inbox as a draft.
/// It never writes to the diary and never uses the network.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        ShareText.useAppLanguage()
        overrideUserInterfaceStyle = SharedChoices.appearance.style
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let host = UIHostingController(rootView: ShareView(model: model) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        } cancel: { [weak self] in
            self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.load(providers) }
    }
}
