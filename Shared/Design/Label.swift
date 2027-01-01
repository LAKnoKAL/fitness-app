import SwiftUI

/// The one number a screen is about, in the narrow heavy figures of a nutrition label.
struct HeroNumber: View {
    let text: String
    let unit: String
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 88
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .lastTextBaseline, spacing: Space.s) {
                        number
                        measure.lineLimit(1)
                    }
                    // Next to a long number a large unit would be cut off. The digits leave room under them, and the comma
                    // needs a part of it.
                    VStack(alignment: .leading, spacing: 0) {
                        number.padding(.bottom, -Space.s)
                        measure.fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.bottom, Space.s)
            } else {
                HStack(alignment: .lastTextBaseline, spacing: Space.s) {
                    number
                    measure.lineLimit(1).minimumScaleFactor(0.5)
                }
            }
        }
        .foregroundStyle(.ink)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text + " " + unit)
    }

    private var number: some View {
        Text(text)
            .font(.system(size: min(size, 132), weight: .heavy).width(.compressed))
            .monospacedDigit()
            .contentTransition(.numericText())
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .layoutPriority(1)
    }

    private var measure: Text { Text(unit).font(.title3.weight(.semibold)) }
}

/// Line across the label. Its weight says how much belongs under it.
struct Rule: View {
    /// The day's budget is the heaviest line of all, a nutrient under it the lightest that can still fill up.
    enum Weight: CGFloat { case hairline = 1, light = 2, heavy = 4, budget = 12 }
    var weight = Weight.hairline

    var body: some View {
        Rectangle().fill(weight == .hairline ? Theme.hairline : Theme.ink).frame(height: weight.rawValue).accessibilityHidden(true)
    }
}

/// A rule that fills up: the heavy line of the label is also the progress bar. Past the target it is full, and a
/// gap shows where the target was.
struct RuleMeter: View {
    /// 1 means the target is reached. `nil` draws an empty line: no target, or nothing known.
    let progress: Double?
    var weight = Rule.Weight.budget
    var tint = Theme.ink

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width, progress = max(progress ?? 0, 0)
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.hairline)
                Rectangle().fill(tint).frame(width: width * min(progress, 1))
                if progress > 1 {
                    Rectangle().fill(Theme.paper).frame(width: Space.xs).offset(x: width / progress)
                }
            }
        }
        .frame(height: weight.rawValue)
        .animation(.smooth, value: progress)
        .accessibilityHidden(true)
    }
}

/// A block of the label: heavy rule, name on the left, total on the right, then rows.
struct LabelSection<Content: View>: View {
    let title: String
    var value: String?
    @ViewBuilder let content: Content

    init(_ title: String, value: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.value = value
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle(title, value: value)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Heading of a block, also used as the header of list sections.
struct SectionTitle: View {
    let title: String
    let value: String?

    init(_ title: String, value: String? = nil) {
        self.title = title
        self.value = value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Rule(weight: .heavy)
            SplitRow {
                Text(title.clearOfEdge).accessibilityLabel(title).accessibilityAddTraits(.isHeader)
            } trailing: {
                if let value { Text(value).monospacedDigit() }
            }
            .font(.headline)
            .foregroundStyle(.ink)
        }
        .padding(.bottom, Space.s)
        .textCase(nil)
        .accessibilityElement(children: .combine)
    }
}

/// Name on the left, number on the right. At the accessibility text sizes the number moves under the name, because half
/// a line is too narrow for a word.
struct LabelRow: View {
    @Environment(\.dynamicTypeSize) private var size
    let name: String
    let value: String
    var detail: String?
    /// Shown after the number in a softer ink: "/ 150 г".
    var target: String?
    /// Second line under the number.
    var valueDetail: String?
    var opens = false
    /// Rows that open nothing, in a list where others do. Their numbers end where those of the others end.
    var keepsArrowSpace = false
    var isStrong = false
    /// The value is a word for "nothing here", which must not look like a number.
    var isMissing = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            if size.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Space.xs) {
                    title
                    if !value.isEmpty { number }
                    if let valueDetail { soft(valueDetail) }
                    if let detail { soft(detail) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: Space.s)
            } else {
                VStack(alignment: .leading, spacing: Space.xs) {
                    title
                    if let detail { soft(detail) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: Space.s)
                VStack(alignment: .trailing, spacing: Space.xs) {
                    number
                    if let valueDetail { soft(valueDetail) }
                }
                .multilineTextAlignment(.trailing)
            }
            if opens { Disclosure() } else if keepsArrowSpace { Disclosure().hidden() }
        }
        .foregroundStyle(.ink)
        .padding(.vertical, Space.m)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var title: some View { Text(name.clearOfEdge).fontWeight(isStrong ? .semibold : .regular).accessibilityLabel(name) }

    private var number: some View {
        (Text(value).fontWeight(isMissing ? .regular : .semibold).foregroundStyle(isMissing ? .inkSoft : .ink) + Text(target.map { " " + $0 } ?? "").foregroundStyle(.inkSoft)).monospacedDigit()
    }

    private func soft(_ text: String) -> some View { Text(text).font(.footnote).foregroundStyle(.inkSoft).monospacedDigit() }
}

/// Something on the left and what belongs to it on the right. At the accessibility text sizes the second goes below.
struct SplitRow<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    var alignment = VerticalAlignment.firstTextBaseline
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        if size.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Space.s) {
                leading
                trailing
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: alignment, spacing: Space.s) {
                leading
                Spacer(minLength: Space.s)
                trailing
            }
        }
    }
}

extension View {
    /// A closed part of a block. Its name reads like a row, and what is inside keeps its own weight.
    func labelDisclosure() -> some View { fontWeight(.semibold).tint(Theme.accent).frame(minHeight: 44) }
}

/// Says that a row opens something.
struct Disclosure: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.inkSoft).accessibilityHidden(true)
    }
}

/// Scrolling screen made of label blocks.
struct LabelPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.xl) { content }
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.s)
        }
        .background(Theme.paper)
        .scrollDismissesKeyboard(.interactively)
    }
}

/// List or form set like the rest of the label: plain rows on paper with hairlines.
struct LabelList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        List {
            Group { content }
                .listRowBackground(Theme.paper)
                .listRowSeparatorTint(Theme.hairline)
                .listRowInsets(EdgeInsets(top: 0, leading: Space.l, bottom: 0, trailing: Space.l))
                .listSectionSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.paper)
        .environment(\.defaultMinListRowHeight, 48)
        .scrollDismissesKeyboard(.interactively)
    }
}

/// Nothing here yet: what this place is for and the way to fill it.
struct EmptyNote<Action: View>: View {
    let title: String
    let hint: String
    @ViewBuilder let action: Action

    init(_ title: String, hint: String, @ViewBuilder action: () -> Action) {
        self.title = title
        self.hint = hint
        self.action = action()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title).font(.title2.weight(.bold)).foregroundStyle(.ink).accessibilityAddTraits(.isHeader)
            Text(hint).foregroundStyle(.inkSoft)
            action.padding(.top, Space.s)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension EmptyNote where Action == EmptyView {
    init(_ title: String, hint: String) { self.init(title, hint: hint) { EmptyView() } }
}

/// Section of a `LabelList`.
struct ListSection<Content: View>: View {
    let title: String
    let value: String?
    let note: String?
    let content: Content

    init(_ title: String, value: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.value = value
        self.note = note
        self.content = content()
    }

    var body: some View {
        Section {
            content
        } header: {
            ListTitle(title, value: value)
        } footer: {
            if let note { ListNote(note) }
        }
    }
}

/// Header of a list section. It stays on top while its rows scroll, so it needs the paper behind it.
struct ListTitle: View {
    let title: String
    let value: String?

    init(_ title: String, value: String? = nil) {
        self.title = title
        self.value = value
    }

    var body: some View {
        SectionTitle(title, value: value)
            .padding(.horizontal, Space.l)
            .padding(.top, Space.l)
            .background(Theme.paper)
            .listRowInsets(EdgeInsets())
    }
}

/// Explanation under a block.
struct FootNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.clearOfEdge).accessibilityLabel(text).font(.footnote).foregroundStyle(.inkSoft).textCase(nil)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Explanation in the footer of a list section.
struct ListNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View { FootNote(text).listNote() }
}

extension String {
    /// The left dot of "Ї" reaches over the edge of the letter, and at the start of a line it would be cut off.
    var clearOfEdge: String { first == "Ї" ? "\u{200A}" + self : self }
}

/// `LabeledContent` set as a label row. At large text sizes the value moves to a line of its own, still on the right,
/// where numbers and menus of a form stand.
struct LabelRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        @Environment(\.dynamicTypeSize) private var size
        let configuration: Configuration

        var body: some View {
            // Switches and date buttons have no text baseline to line up with.
            SplitRow(alignment: .center) {
                VStack(alignment: .leading, spacing: Space.xs) { configuration.label }.foregroundStyle(.ink)
            } trailing: {
                configuration.content.fontWeight(.semibold).monospacedDigit().multilineTextAlignment(.trailing).foregroundStyle(.ink)
                    .frame(maxWidth: size.isAccessibilitySize ? .infinity : nil, alignment: .trailing)
            }
            // Switches and menus are taller than a line of text and bring air of their own.
            .padding(.vertical, size.isAccessibilitySize ? Space.m : Space.s)
            .contentShape(.rect)
        }
    }
}

struct LabelToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(Theme.switchOn)
    }
}

/// Text field on a raised surface.
struct FilledFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .padding(.horizontal, Space.m)
            // Only a field with several lines is tall enough to need it.
            .padding(.vertical, Space.s)
            .frame(minHeight: 44)
            .background(Theme.raised, in: .rect(cornerRadius: Radius.control))
    }
}

extension View {
    /// A list puts a footer in the middle of the height of a row, so the gap above it would depend on its length.
    func listNote() -> some View { padding(.top, Space.s).frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading) }

    /// A section without a heading goes on with the rows above it, so it needs the line between them.
    func continuesList() -> some View { listSectionSeparator(.visible, edges: .top).listSectionSeparatorTint(Theme.hairline) }

    /// Keeps the one next step at the bottom of a screen.
    func bottomAction(@ViewBuilder _ action: () -> some View) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            action()
                .primaryActionStyle()
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.s)
                .background { Theme.paper.overlay(alignment: .top) { Rule() }.ignoresSafeArea(edges: .bottom) }
        }
    }

    /// Styles every screen shares. Sheets start a new environment, so they need it as well.
    func labelStyles() -> some View {
        foregroundStyle(.ink)
            .tint(Theme.accent)
            .labeledContentStyle(LabelRowStyle())
            .toggleStyle(LabelToggleStyle())
    }
}
