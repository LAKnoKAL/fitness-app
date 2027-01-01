import SwiftUI

/// Row of a list that leads to another page, with the same arrow as every other row. The one iOS draws is paler than a
/// control may be.
struct PageLink<Destination: View, Label: View>: View {
    private let destination: () -> Destination
    private let label: () -> Label

    init(@ViewBuilder destination: @escaping () -> Destination, @ViewBuilder label: @escaping () -> Label) {
        self.destination = destination
        self.label = label
    }

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: Space.s) {
                label().frame(maxWidth: .infinity, alignment: .leading)
                Disclosure()
            }
        }
        .navigationLinkIndicatorVisibility(.hidden)
    }
}

extension PageLink where Label == Text {
    init(_ title: String, @ViewBuilder destination: @escaping () -> Destination) {
        self.init(destination: destination) { Text(title) }
    }
}
