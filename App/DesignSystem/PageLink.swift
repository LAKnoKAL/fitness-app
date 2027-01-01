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
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                label().frame(maxWidth: .infinity, alignment: .leading)
                Disclosure()
            }
        }
        .navigationLinkIndicatorVisibility(.hidden)
    }
}

extension PageLink where Label == PageTitle {
    init(_ title: String, @ViewBuilder destination: @escaping () -> Destination) {
        self.init(destination: destination) { PageTitle(text: title) }
    }
}

/// Name of a page with the air of any other row.
struct PageTitle: View {
    let text: String

    var body: some View { Text(text).padding(.vertical, Space.m) }
}
