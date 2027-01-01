import SwiftUI

/// The one thing to do next. At most one on a screen.
struct PrimaryButtonStyle: ButtonStyle {
    var isWide = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(RowLabelStyle(hasColumn: false))
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.s)
            .frame(maxWidth: isWide ? .infinity : nil, minHeight: 52)
            .foregroundStyle(isEnabled ? Theme.onAccent : Theme.inkSoft)
            .background(isEnabled ? Theme.accent : Theme.raised, in: .rect(cornerRadius: Radius.panel))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(.rect)
    }
}

/// Everything else that can be done here.
struct SecondaryButtonStyle: ButtonStyle {
    var isWide = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(RowLabelStyle(hasColumn: false))
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.s)
            .frame(maxWidth: isWide ? .infinity : nil, minHeight: isWide ? 52 : 44)
            .foregroundStyle(isEnabled ? Theme.accent : Theme.inkSoft)
            .background(Theme.raised, in: .rect(cornerRadius: isWide ? Radius.panel : Radius.control))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
    }
}

/// One of a few short choices in a row: ½, ⅓, "Усе".
struct ChoiceButtonStyle: ButtonStyle {
    let isChosen: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(isChosen ? Theme.paper : Theme.ink)
            .background(isChosen ? Theme.ink : Theme.raised, in: .rect(cornerRadius: Radius.control))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
    }
}

/// Symbol and words of a row. The words keep an edge of their own when they need a second line, which the layout of a list
/// does not give them, and which takes the full width of a row even inside a small button.
struct RowLabelStyle: LabelStyle {
    /// One width for every symbol, so that the words of neighbours line up.
    var hasColumn = true

    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration, hasColumn: hasColumn) }

    private struct Row: View {
        @Environment(\.dynamicTypeSize) private var size
        let configuration: Configuration
        let hasColumn: Bool

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                // The largest text needs the room of the column.
                configuration.icon.frame(width: hasColumn && !size.isAccessibilitySize ? 28 : nil, alignment: .leading).accessibilityHidden(true)
                configuration.title.multilineTextAlignment(.leading)
            }
        }
    }
}

/// Something to do, set as a row of a list.
struct RowActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(RowLabelStyle())
            .fontWeight(.semibold)
            .foregroundStyle(!isEnabled ? Theme.inkSoft : configuration.role == .destructive ? Theme.clay : Theme.accent)
            .padding(.vertical, Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}

extension View {
    func rowActionStyle() -> some View { buttonStyle(RowActionStyle()) }
    func primaryActionStyle() -> some View { buttonStyle(PrimaryButtonStyle()) }
    func secondaryActionStyle() -> some View { buttonStyle(SecondaryButtonStyle()) }
    /// Same, only as wide as its words.
    func compactActionStyle() -> some View { buttonStyle(SecondaryButtonStyle(isWide: false)) }

    /// A button in the bar that waits for something to be filled in. The ink of `labelStyles` would hide the grey of iOS.
    func confirms(when isReady: Bool) -> some View {
        disabled(!isReady).foregroundStyle(isReady ? Theme.ink : Theme.inkSoft)
    }
}
