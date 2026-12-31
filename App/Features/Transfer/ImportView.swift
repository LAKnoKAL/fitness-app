import SwiftUI
import TrackerDomain
import UniformTypeIdentifiers

/// Brings an archive back: pick a file, look at what it would change, then add it as one step.
struct ImportView: View {
    @State private var archive: DiaryArchive?
    @State private var isPicking = false
    @State private var isReading = false
    @State private var failure: String?

    init(archive: DiaryArchive? = nil) { _archive = State(initialValue: archive) }

    var body: some View {
        Group {
            if let archive { ImportReview(archive: archive) } else { start.navigationTitle(tr("transfer.import")) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.json]) { result in
            Task { await read(result) }
        }
    }

    private var start: some View {
        LabelPage {
            EmptyNote(tr("transfer.importTitle"), hint: tr("transfer.importHint"))
            if let failure { Notice(.problem, failure + " " + tr("transfer.nothingChanged")) }
        }
        .bottomAction {
            Button { isPicking = true } label: {
                if isReading { ProgressView().accessibilityLabel(tr("transfer.reading")) } else { Text(tr("transfer.pickFile")) }
            }
            .disabled(isReading)
            .accessibilityIdentifier("import.pick")
        }
    }

    private func read(_ result: Result<URL, any Error>) async {
        isReading = true
        defer { isReading = false }
        failure = nil
        do {
            let url = try result.get()
            archive = try await Task.detached { try ArchiveFile.read(url) }.value
        } catch {
            failure = TransferMessage.text(for: error)
        }
    }
}

nonisolated enum ArchiveFile {
    /// Reads and checks a picked file. The file itself is never changed or kept.
    static func read(_ url: URL) throws -> DiaryArchive {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let limit = DiaryArchive.maximumBytes
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit {
            throw ArchiveError.tooLarge(bytes: size, limit: limit)
        }
        var data: Result<Data, any Error> = .failure(CocoaError(.fileReadUnknown))
        var problem: NSError?
        // A file from a cloud folder may have to be downloaded first.
        NSFileCoordinator().coordinate(readingItemAt: url, error: &problem) { url in data = Result { try Data(contentsOf: url) } }
        if let problem { throw problem }
        return try DiaryArchive(reading: data.get())
    }
}
