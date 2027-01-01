import SwiftUI
import TrackerDomain

/// Decimal entry that accepts a comma or a dot and keeps exactly what was typed.
struct DecimalField: View {
    let title: String
    @Binding var value: Rational?
    var placeholder = "0"
    /// Decimal comma for Ukrainian, dot for English.
    @Environment(AppModel.self) private var app
    @State private var text = ""
    @State private var lastWritten: Rational?
    /// Everything typed since the value last caught up. It comes back with a delay, and an old one shown again would wipe
    /// out the digits typed in the meantime.
    @State private var onTheirWay: [Rational?] = []
    /// Text the field set itself. It may be rounded, and reading it back would change the value just by showing it.
    @State private var shown: String?
    @FocusState private var isFocused: Bool
    @Environment(\.taps) private var taps

    var body: some View {
        TextField(title, text: $text, prompt: Text(placeholder).foregroundStyle(.inkSoft))
            .keyboardType(.decimalPad)
            .focused($isFocused)
            .onChange(of: taps) { isFocused = true }
            .onChange(of: isFocused) { _, focused in
                onTheirWay = []
                // The next digit replaces the old amount instead of joining it.
                guard focused, !text.isEmpty else { return }
                Task { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }
            }
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .accessibilityLabel(title)
            .onAppear { show(value) }
            .onChange(of: value) { _, new in
                if new == lastWritten { onTheirWay = [] } else if !onTheirWay.contains(new) { show(new) }
            }
            .onChange(of: text) { _, new in
                guard new != shown else { return }
                shown = nil
                let parsed = Self.parse(new)
                guard parsed != lastWritten else { return }
                onTheirWay.append(parsed)
                lastWritten = parsed
                value = parsed
            }
    }

    private func show(_ value: Rational?) {
        lastWritten = value
        text = value.map(Self.text) .map { $0.replacingOccurrences(of: ".", with: app.preferences.numberStyle.decimalSeparator) } ?? ""
        shown = text
    }

    /// Without separators between thousands: "1,500" with one digit changed would be read as one and a half. All digits
    /// of a decimal such as 0.0625, and three places of a number like one third.
    static func text(_ value: Rational) -> String {
        value.text(places: value.rounded(places: 8) == value ? 8 : 3, trimmingZeros: true)
    }

    /// `nil` for empty or unreadable text. Never negative.
    static func parse(_ text: String) -> Rational? {
        var normalized = TextNormalizer.normalize(text).filter { $0 != " " }
        // "12," is on its way to 12,5 and means 12 until then. ",5" is a half.
        if let last = normalized.last, ",.".contains(last) { normalized.removeLast() }
        if let first = normalized.first, ",.".contains(first) { normalized = "0" + normalized }
        let numbers = NumberScanner.scan(normalized)
        guard numbers.count == 1, numbers[0].range == 0..<normalized.count else { return nil }
        return numbers[0].value
    }
}

/// Name on the left, field on the right. The field says the name itself, so VoiceOver does not hear it twice.
struct FieldRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        LabeledContent { content } label: { Text(title).accessibilityHidden(true) }
    }
}

extension View {
    /// The surface of everything that can be filled in, behind a number of a row.
    func filledNumber() -> some View { modifier(FilledSurface(isNumber: true)) }
    /// The same as wide as the row allows, for the one number a form is about.
    func filledAmount() -> some View { modifier(FilledSurface(isNumber: false)) }
    /// The same for a few words, which are read and not compared like numbers.
    func filledWords() -> some View { fontWeight(.regular).multilineTextAlignment(.leading).modifier(FilledSurface(isNumber: false)) }
}

extension EnvironmentValues {
    /// Counts the taps next to a number field, on its surface or its row, that are meant for it.
    @Entry fileprivate var taps = 0
}

private struct FilledSurface: ViewModifier {
    let isNumber: Bool
    @ScaledMetric private var numberWidth: CGFloat = 96
    @Environment(\.taps) private var tapsOnRow
    @State private var taps = 0

    func body(content: Content) -> some View {
        content
            .environment(\.taps, tapsOnRow + taps)
            .padding(.horizontal, Space.s)
            .padding(.vertical, Space.xs)
            .frame(minWidth: 72, maxWidth: isNumber ? numberWidth : .infinity, minHeight: 36)
            .background {
                // The field itself is only as tall as its text, so the surface takes the taps around it.
                RoundedRectangle(cornerRadius: Radius.control).fill(Theme.raised)
                    .contentShape(Rectangle().inset(by: -Space.xs))
                    .onTapGesture { taps += 1 }
                    .accessibilityHidden(true)
            }
    }
}

/// Label on the left, amount and fixed unit on the right.
struct AmountRow: View {
    let title: String
    let unit: String
    /// "<" or "≈", as it is printed. It goes with the number it belongs to.
    var sign: String?
    @Binding var value: Rational?
    @State private var taps = 0

    var body: some View {
        FieldRow(title) {
            HStack(spacing: Space.s) {
                if let sign { Text(sign).foregroundStyle(.inkSoft) }
                DecimalField(title: unit.isEmpty ? title : title + ", " + unit, value: $value, placeholder: Display.unknown)
                    .filledNumber()
                Text(unit).layoutPriority(1).foregroundStyle(.inkSoft).accessibilityHidden(true)
            }
        }
        // There is nothing else to tap here, so the whole row leads to its field.
        .onTapGesture { taps += 1 }
        .environment(\.taps, taps)
    }
}

extension View {
    /// iOS moves a field above the keyboard, but not above the button that stands on it, where nobody could read what is
    /// being typed.
    func keepsFieldsInView() -> some View {
        onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            UIApplication.shared.sendAction(#selector(UIResponder.scrollAboveBar), to: nil, from: nil, for: nil)
        }
    }
}

private extension UIResponder {
    /// Sent to whatever is being typed into.
    @objc func scrollAboveBar() {
        guard let field = self as? UIView,
              let page = sequence(first: field, next: \.superview).dropFirst().first(where: { $0 is UIScrollView }) as? UIScrollView
        else { return }
        page.scrollRectToVisible(field.convert(field.bounds.insetBy(dx: 0, dy: -Space.l), to: page), animated: true)
    }
}
