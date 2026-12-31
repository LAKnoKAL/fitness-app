import SwiftUI

/// The one thing to do next. At most one on a screen.
struct PrimaryButtonStyle: ButtonStyle {
    var isWide = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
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
            .padding(.horizontal, Space.m)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(isChosen ? Theme.paper : Theme.ink)
            .background(isChosen ? Theme.ink : Theme.raised, in: .rect(cornerRadius: Radius.control))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
    }
}

/// Something to do, set as a row of a list.
struct RowActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold)
            .foregroundStyle(!isEnabled ? Theme.inkSoft : configuration.role == .destructive ? Theme.clay : Theme.accent)
            .padding(.vertical, Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.rect)
    }
}

extension View {
    func rowActionStyle() -> some View { buttonStyle(RowActionStyle()) }
    func primaryActionStyle() -> some View { buttonStyle(PrimaryButtonStyle()) }
    func secondaryActionStyle() -> some View { buttonStyle(SecondaryButtonStyle()) }
    /// Same, only as wide as its words.
    func compactActionStyle() -> some View { buttonStyle(SecondaryButtonStyle(isWide: false)) }
}
