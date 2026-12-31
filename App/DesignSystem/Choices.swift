import SwiftUI

/// A few short choices, side by side while they fit.
struct ChoiceRow<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    let id: (Option) -> String

    var body: some View {
        FlowLayout(spacing: Space.s) {
            ForEach(options, id: \.self) { option in
                Button(title(option)) { selection = option }
                    .buttonStyle(ChoiceButtonStyle(isChosen: option == selection))
                    .accessibilityAddTraits(option == selection ? .isSelected : [])
                    .accessibilityIdentifier(id(option))
            }
        }
        .padding(.vertical, Space.xs)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}

/// Places views in rows and starts a new row when the next one does not fit.
nonisolated struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(in: proposal.width ?? .infinity, subviews)
        return CGSize(
            width: proposal.width ?? rows.map(\.width).max() ?? 0,
            height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(in: bounds.width, subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = size(of: subviews[index], in: bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func size(of view: LayoutSubview, in width: CGFloat) -> CGSize {
        let ideal = view.sizeThatFits(.unspecified)
        return ideal.width <= width ? ideal : view.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    private func rows(in width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        for index in subviews.indices {
            let size = size(of: subviews[index], in: width)
            if var row = rows.last, row.width + spacing + size.width <= width {
                row.items.append(index)
                row.width += spacing + size.width
                row.height = max(row.height, size.height)
                rows[rows.count - 1] = row
            } else {
                rows.append(Row(items: [index], width: size.width, height: size.height))
            }
        }
        return rows
    }
}

/// Shows the chosen value and opens the list. A plain menu picker cuts long names in the middle and cannot explain
/// them.
struct MenuRow<Options: View>: View {
    let title: String
    var detail: String?
    let value: String
    @ViewBuilder let options: Options

    var body: some View {
        Menu { options } label: {
            LabeledContent {
                HStack(spacing: Space.xs) {
                    Text(value)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
                }
                .fontWeight(.regular)
                .foregroundStyle(Theme.accent)
            } label: {
                Text(title)
                if let detail { Text(detail).font(.footnote).foregroundStyle(.inkSoft) }
            }
            .multilineTextAlignment(.leading)
        }
    }
}
