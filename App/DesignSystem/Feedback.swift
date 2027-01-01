import SwiftUI

/// Inline message next to the thing it is about, with one way forward.
struct Notice: View {
    enum Kind { case info, caution, problem }

    let kind: Kind
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?

    init(_ kind: Kind, _ text: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.kind = kind
        self.text = text
        self.actionTitle = actionTitle
        self.action = action
    }

    private var symbol: String {
        switch kind {
        case .info: "info.circle"
        case .caution: "exclamationmark.circle"
        case .problem: "exclamationmark.triangle"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Rectangle().fill(kind == .info ? Theme.hairline : Theme.clay).frame(width: Space.xs).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                    Image(systemName: symbol).foregroundStyle(kind == .info ? Theme.inkSoft : Theme.clay).accessibilityHidden(true)
                    Text(text).foregroundStyle(.ink).fixedSize(horizontal: false, vertical: true)
                }
                if let actionTitle, let action {
                    Button(action: action) { Text(actionTitle).multilineTextAlignment(.leading) }
                        .fontWeight(.semibold).foregroundStyle(Theme.accent).frame(minHeight: 44)
                }
            }
            .font(.subheadline)
            .padding(.vertical, Space.xs)
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityElement(children: .combine)
    }
}

/// Result of loading a screen.
enum LoadState<Value> {
    case loading
    case loaded(Value)
    case failed(String)

    var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }
}

/// Shows loading, failure with retry, or the content. Content stays on screen while it reloads.
struct LoadView<Value, Content: View>: View {
    let state: LoadState<Value>
    let retry: () -> Void
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        switch state {
        case .loading:
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.paper)
        case .loaded(let value):
            content(value)
        case .failed(let message):
            LabelPage {
                EmptyNote(tr("common.loadFailed"), hint: message) {
                    Button(tr("common.retry"), action: retry).secondaryActionStyle()
                }
            }
        }
    }
}

/// Confirms the last change and takes it back.
struct UndoBanner: View {
    @Environment(AppModel.self) private var app
    let offer: AppModel.UndoOffer
    @State private var failure: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        SplitRow(alignment: .center) {
            VStack(alignment: .leading, spacing: 0) {
                Text(failure ?? tr("operation.\(offer.action.rawValue)")).font(.subheadline.weight(.semibold))
                if failure == nil, let subject = offer.subject { Text(subject).font(.footnote) }
            }
            .lineLimit(typeSize.isAccessibilitySize || failure != nil ? 3 : 1)
        } trailing: {
            if failure == nil {
                TaskButton(tr("common.undo")) { await undo() }
                    .font(.subheadline.weight(.bold))
                    .frame(minHeight: 44)
                    .buttonStyle(.plain)
                    .underline()
                    .accessibilityIdentifier("undo.button")
            }
        }
        .foregroundStyle(Theme.paper)
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.xs)
        .frame(minHeight: 52)
        .background(Theme.ink, in: .rect(cornerRadius: Radius.panel))
        .accessibilityElement(children: .contain)
        .task(id: offer.id) {
            failure = nil
            AccessibilityNotification.Announcement(
                [tr("operation.\(offer.action.rawValue)"), offer.subject].compactMap(\.self).joined(separator: ", ")
            ).post()
            // People using VoiceOver or Switch Control need longer to reach the button.
            try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning ? 30 : 8))
            if !Task.isCancelled { withAnimation { app.dismissUndoOffer(offer.id) } }
        }
    }

    private func undo() async {
        do {
            try await app.undo(offer.id)
        } catch {
            failure = UserMessage.text(for: error)
        }
    }
}
