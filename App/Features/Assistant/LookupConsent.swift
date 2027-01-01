import SwiftUI
import TrackerDomain

extension View {
    /// Asks before search words or a barcode leave the phone for the first time, and names who gets them.
    func asksForLookup(of words: Binding<String?>, onAllowed: @escaping (String) -> Void) -> some View {
        modifier(LookupConsent(words: words, onAllowed: onAllowed))
    }
}

private struct LookupConsent: ViewModifier {
    @Environment(AppModel.self) private var app
    /// What would be sent. `nil` while nobody is asked.
    @Binding var words: String?
    let onAllowed: (String) -> Void
    @State private var problem: String?

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                tr("lookup.question", words ?? ""), isPresented: Binding(get: { words != nil }, set: { if !$0 { words = nil } }),
                titleVisibility: .visible, presenting: words
            ) { words in
                Button(tr("lookup.allow")) { allow(words) }.accessibilityIdentifier("lookup.allow")
            } message: { _ in
                if let recipient = app.cloud.lookup(in: app)?.recipient {
                    let market = app.preferences.market
                    Text(tr("lookup.explain", recipient.organization, recipient.host, Localizer.locale.localizedString(forRegionCode: market) ?? market))
                }
            }
            .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {}
    }

    private func allow(_ words: String) {
        guard let lookup = app.cloud.lookup(in: app) else { return }
        do {
            try app.cloud.set(CloudDisclosure(lookup), isAllowed: true, in: app)
            onAllowed(words)
        } catch {
            problem = UserMessage.text(for: error)
        }
    }
}
