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
    /// Text the field set itself. It may be rounded, and reading it back would change the value just by showing it.
    @State private var shown: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, text: $text, prompt: Text(placeholder).foregroundStyle(.inkSoft))
            .keyboardType(.decimalPad)
            .focused($isFocused)
            .onChange(of: isFocused) { _, focused in
                // The next digit replaces the old amount instead of joining it.
                guard focused, !text.isEmpty else { return }
                Task { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }
            }
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .accessibilityLabel(title)
            .onAppear { show(value) }
            .onChange(of: value) { _, new in if new != lastWritten { show(new) } }
            .onChange(of: text) { _, new in
                guard new != shown else { return }
                shown = nil
                let parsed = Self.parse(new)
                lastWritten = parsed
                if parsed != value { value = parsed }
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

/// Label on the left, amount and fixed unit on the right.
struct AmountRow: View {
    let title: String
    let unit: String
    /// "<" or "≈", as it is printed. It goes with the number it belongs to.
    var sign: String?
    @Binding var value: Rational?

    var body: some View {
        FieldRow(title) {
            HStack(spacing: Space.s) {
                if let sign { Text(sign).foregroundStyle(.inkSoft) }
                DecimalField(title: unit.isEmpty ? title : title + ", " + unit, value: $value, placeholder: Display.unknown)
                    .frame(minWidth: 60)
                Text(unit).layoutPriority(1).foregroundStyle(.inkSoft).accessibilityHidden(true)
            }
        }
    }
}
