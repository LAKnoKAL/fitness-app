import Foundation
import TrackerDomain

nonisolated enum ExportFormat: String, CaseIterable, Sendable {
    /// The diary as JSON. The only format that can be read back.
    case archive
    case csv
    case pdf
}

/// What the person asked for.
nonisolated struct ExportRequest: Hashable, Sendable {
    var format: ExportFormat
    var page: ReportPage
    /// Tables of the whole diary instead of one period.
    var coversEverything = false
    /// Sensitive parts start switched off in files that are easy to read and pass on.
    var parts: Set<ExportPart> = []
    var sections = Set(ArchiveSection.allCases)

    /// A printed report always has a period of its own, whatever was chosen for the tables before.
    var coversWholeDiary: Bool { format == .csv && coversEverything }
    /// Apple Health totals are never part of an archive.
    var needsHealth: Bool { format != .archive && !parts.isDisjoint(with: [.health, .weight]) }
}

/// Something the file will hold, and how much of it.
nonisolated struct ExportLine: Identifiable, Equatable, Sendable {
    let name: String
    let value: String
    var id: String { name }
}

/// Collects what was asked for and turns it into files. Nothing is written here.
struct ExportMaker {
    let app: AppModel

    // MARK: Before

    /// What the file would hold right now.
    func lines(of request: ExportRequest) async throws -> [ExportLine] {
        switch request.format {
        case .archive:
            let counts = Dictionary(grouping: try await archive(request.sections).entries, by: \.key.kind).mapValues(\.count)
            return RecordGroup.allCases.compactMap { group in
                let count = group.kinds.compactMap { counts[$0] }.reduce(0, +)
                return count == 0 ? nil : ExportLine(name: group.name, value: tr("transfer.records", count))
            }
        case .csv:
            return try await content(request).tables.map {
                ExportLine(name: tr("transfer.table.\($0.id)"), value: tr("transfer.rows", $0.table.rows.count))
            }
        case .pdf:
            return PdfReport(content: try await pdfContent(request), app: app).lines
        }
    }

    // MARK: Making

    func files(for request: ExportRequest) async throws -> [ExportFile] {
        switch request.format {
        case .archive:
            let archive = try await archive(request.sections)
            let name = "diary-\(app.today.iso).json"
            return [ExportFile(name: name, data: try await Task.detached { try archive.encoded() }.value)]
        case .csv:
            let content = try await content(request), tables = content.tables
            let words = ExportWords(display: app.display, content: content)
            let dialect: CSVDialect = app.preferences.language == .ukrainian ? .semicolon : .comma
            let labelled = tables.map { ($0, words.labels(for: $0.table)) }
            let period = Self.fileName(content.range)
            return await Task.detached {
                labelled.map { table, labels in
                    ExportFile(name: "diary-\(period)-\(table.id).csv", data: table.table.data(dialect, labels: labels))
                }
            }.value
        case .pdf:
            let content = try await pdfContent(request)
            let data = try await PdfReport(content: content, app: app).data()
            return [ExportFile(name: "diary-\(Self.fileName(content.details.range)).pdf", data: data)]
        }
    }

    private func archive(_ sections: Set<ArchiveSection>) async throws -> DiaryArchive {
        let calendar = app.calendar, now = app.clock.now
        return try await app.load { try DiaryArchive(exporting: sections, from: $0, calendar: calendar, at: now) }
    }

    /// The report the screens show, without the parts that were not chosen.
    func pdfContent(_ request: ExportRequest) async throws -> PdfContent {
        let engine = app.reportEngine, preferences = app.preferences, page = request.page, parts = request.parts
        // The report compares with the period before.
        let details = try await content(request, reading: app.healthDays(behind: page))
        let health = app.health.snapshot
        let report = try await app.load {
            try ExportContent.report(
                page.scope, containing: page.day, parts: parts, engine: engine, preferences: preferences, health: health, from: $0
            )
        }
        return PdfContent(report: report, details: details)
    }

    /// Reads the days from Apple Health that were never read, or a file would lack them without a word.
    private func content(_ request: ExportRequest, reading days: DayRange? = nil) async throws -> ExportContent {
        let calendar = app.calendar, preferences = app.preferences, now = app.clock.now, isWhole = request.coversWholeDiary
        let range = isWhole
            ? try await app.load { try ExportContent.wholeDiary(calendar: calendar, now: now, from: $0) }
            : app.reportEngine.range(request.page.scope, containing: request.page.day)
        if request.needsHealth { await app.health.show(days ?? range) }
        let health = app.health.snapshot
        return try await app.load {
            try ExportContent.load(
                range, isWhole: isWhole, parts: request.parts, calendar: calendar, now: now, preferences: preferences,
                health: health, from: $0
            )
        }
    }

    /// ASCII only, so that the name survives mail programs and other systems.
    private static func fileName(_ range: DayRange) -> String {
        range.count == 1 ? range.start.iso : range.start.iso + "_" + range.last.iso
    }
}

/// Kinds of records in the words a person uses for them.
nonisolated enum RecordGroup: String, CaseIterable, Sendable {
    case meals, foods, batches, days, goals, weight, products, schedules, doses, preferences

    var kinds: [RecordKind] {
        switch self {
        case .meals: [.meal]
        case .foods: [.food, .recipe, .habit]
        case .batches: [.batch]
        case .days: [.dayReview]
        case .goals: [.goal, .goalOverride]
        case .weight: [.weight]
        case .products: [.product, .stock]
        case .schedules: [.schedule]
        case .doses: [.dose, .occurrence]
        case .preferences: [.preferences]
        }
    }

    init?(_ kind: RecordKind) {
        guard let group = Self.allCases.first(where: { $0.kinds.contains(kind) }) else { return nil }
        self = group
    }

    @MainActor var name: String { tr("transfer.group.\(rawValue)") }
}
