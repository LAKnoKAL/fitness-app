import SwiftUI
import TrackerDomain

/// One part of a printed report. Its heading never ends a page, and its column names come back on every page it runs to.
struct PdfSection {
    let title: String?
    let columns: AnyView?
    let rows: [AnyView]
    /// Things listed in it, where some rows are only headings.
    let count: Int

    var heading: AnyView? { title.map { AnyView(SectionTitle($0).padding(.top, Space.xl)) } }

    init(_ title: String?, columns: AnyView? = nil, rows: [AnyView], count: Int? = nil) {
        self.title = title
        self.columns = columns
        self.rows = rows
        self.count = count ?? rows.count
    }
}

/// A4 sheets set with the same type and rules as the screens. The type is made for a phone held close, so the page is laid
/// out larger and scaled down: body text ends up at 10.5 points.
struct PdfPaper {
    private static let a4 = CGSize(width: 595.2, height: 841.8)
    private static let scale: CGFloat = 0.62
    private static let size = CGSize(width: a4.width / scale, height: a4.height / scale)
    private static let margin = Space.xxl + Space.xl
    private static let width = size.width - margin * 2
    private static let footerHeight = Space.xxl

    let title: String
    let locale: Locale

    /// Draws the sections one after another and numbers the pages.
    func data(_ sections: [PdfSection], footer: (_ page: Int, _ count: Int) -> String) async throws -> Data {
        let pages = await pages(of: sections)
        let file = NSMutableData()
        var box = CGRect(origin: .zero, size: Self.a4)
        guard let consumer = CGDataConsumer(data: file),
              let context = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary)
        else { throw CocoaError(.fileWriteUnknown) }
        for (index, blocks) in pages.enumerated() {
            let page = PdfPage(blocks: blocks, footer: footer(index + 1, pages.count), margin: Self.margin, size: Self.size)
            context.beginPDFPage(nil)
            context.scaleBy(x: Self.scale, y: Self.scale)
            ImageRenderer(content: styled(page)).render { _, draw in draw(context) }
            context.endPDFPage()
            await Task.yield()
        }
        context.closePDF()
        return file as Data
    }

    private func pages(of sections: [PdfSection]) async -> [[AnyView]] {
        let room = Self.size.height - Self.margin * 2 - Self.footerHeight
        var pages: [[AnyView]] = [], page: [AnyView] = [], left = room
        func turn() {
            pages.append(page)
            page = []
            left = room
        }
        for section in sections {
            let top = [section.heading, section.columns].compactMap(\.self)
            let topHeight = top.map(height).reduce(0, +), columnsHeight = section.columns.map(height) ?? 0
            for (index, row) in section.rows.enumerated() {
                let rowHeight = height(row)
                if index == 0 {
                    if topHeight + rowHeight > left, !page.isEmpty { turn() }
                    page += top
                    left -= topHeight
                } else if rowHeight > left {
                    turn()
                    if let columns = section.columns {
                        page.append(columns)
                        left -= columnsHeight
                    }
                }
                page.append(row)
                left -= rowHeight
                if index.isMultiple(of: 20) { await Task.yield() }
            }
        }
        if !page.isEmpty { pages.append(page) }
        return pages
    }

    private func height(_ view: AnyView) -> CGFloat {
        var height: CGFloat = 0
        ImageRenderer(content: styled(view.frame(width: Self.width).fixedSize(horizontal: false, vertical: true))).render { size, _ in
            height = size.height
        }
        return height
    }

    /// Paper is white and the letters keep one size, whatever the phone is set to.
    private func styled(_ view: some View) -> some View {
        view.labelStyles()
            .environment(\.colorScheme, .light)
            .environment(\.locale, locale)
            .dynamicTypeSize(.large)
    }
}

private struct PdfPage: View {
    let blocks: [AnyView]
    let footer: String
    let margin: CGFloat
    let size: CGSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { blocks[$0] }
            Spacer(minLength: 0)
            Rule()
            Text(footer).font(.footnote).monospacedDigit().foregroundStyle(.inkSoft).padding(.top, Space.s)
        }
        .padding(margin)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Theme.paper)
    }
}

/// Table row on paper: words on the left, numbers in columns of one width.
struct PdfRow: View {
    let name: String
    var details: [String] = []
    let cells: [String]
    var isStrong = false
    var isHeader = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(name)
                    ForEach(details, id: \.self) { Text($0).font(.footnote).foregroundStyle(.inkSoft) }
                }
                Spacer(minLength: 0)
                ForEach(cells.indices, id: \.self) { index in
                    Text(cells[index]).monospacedDigit().multilineTextAlignment(.trailing)
                        .frame(width: cells.count == 1 ? 216 : 108, alignment: .trailing)
                }
            }
            .font(isHeader ? .footnote : .body)
            .fontWeight(isStrong ? .semibold : .regular)
            .foregroundStyle(isHeader ? Theme.inkSoft : Theme.ink)
            .padding(.vertical, Space.s)
            Rule()
        }
    }
}
