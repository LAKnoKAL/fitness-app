import Observation
import SwiftUI
import TrackerAdapters
import TrackerDomain
import TrackerInbox

/// One picture in a conversation: upright, without place, time or camera data, and read on this phone.
@Observable
final class Picture: Identifiable {
    /// Short name that evidence refers to, for example "img-1".
    let id: String
    private(set) var data: Data
    private(set) var image: UIImage
    private(set) var reading: RecognizedImage?
    private(set) var isReading = false
    /// Goes up when the pixels change.
    private(set) var edition = 0
    private var task: Task<RecognizedImage?, Never>?
    private var small: (edition: Int, covered: Set<Int>, jpeg: JPEGImage)?

    /// `data` must be prepared already. See `prepared`.
    init?(id: String, data: Data) {
        guard let image = UIImage(data: data) else { return nil }
        self.id = id
        self.data = data
        self.image = image
        read()
    }

    /// Redraws a photo or a file from another app, so that only its pixels are kept.
    static func prepared(_ raw: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) { ImagePreparation.upright(raw) }.value
    }

    /// What was read from the pixels as they are now, once the phone is done with it.
    func finishedReading() async -> RecognizedImage? {
        while let current = task {
            let result = await current.value
            if current == task { return result }
        }
        return nil
    }

    /// The picture as it is sent, made once for the same pixels. The lines in `covered` are painted over in this copy,
    /// so an address on a delivery screenshot stays here. The picture on this phone keeps them.
    func small(maxBytes: Int, covering covered: Set<Int> = []) async -> JPEGImage? {
        if let small, small.edition == edition, small.covered == covered { return small.jpeg }
        let data = data, edition = edition, lines = reading?.lines ?? []
        let areas = covered.filter(lines.indices.contains).map { lines[$0].box.widened }
        let prepared = await Task.detached(priority: .userInitiated) { () -> Data? in
            // A picture that could not be painted over must not go as it is.
            guard let hidden = areas.isEmpty ? data : ImagePreparation.redacted(data, areas: areas) else { return nil }
            return ImagePreparation.upright(hidden, maxBytes: maxBytes)
        }.value
        guard let jpeg = prepared.flatMap(JPEGImage.init) else { return nil }
        if edition == self.edition { small = (edition, covered, jpeg) }
        return jpeg
    }

    enum Edit: Sendable { case turnRight, crop(NormalizedRect), hide([NormalizedRect]) }

    /// Changes the pixels themselves. What was cut off or covered is gone, also for any later analysis.
    func apply(_ edits: [Edit]) async {
        let original = data
        let edited = await Task.detached(priority: .userInitiated) {
            edits.reduce(original) { data, edit in
                switch edit {
                case .turnRight: ImagePreparation.rotatedRight(data) ?? data
                case .crop(let area): ImagePreparation.cropped(data, to: area) ?? data
                case .hide(let areas): ImagePreparation.redacted(data, areas: areas) ?? data
                }
            }
        }.value
        guard edited != data, let image = UIImage(data: edited) else { return }
        data = edited
        self.image = image
        edition += 1
        read()
    }

    private static func turned(_ data: Data, right quarterTurns: Int) async -> Data? {
        guard quarterTurns > 0 else { return nil }
        return await Task.detached(priority: .userInitiated) {
            (0..<quarterTurns).reduce(Optional(data)) { data, _ in data.flatMap { ImagePreparation.rotatedRight($0) } }
        }.value
    }

    private func read() {
        task?.cancel()
        isReading = true
        reading = nil
        let data = data, id = id, edition = edition
        // Stored inside the task itself, so whoever waited for it finds the reading in place.
        task = Task {
            let result = try? await VisionRecognizer().recognize(data, id: id)
            // A page that was photographed sideways is turned the way it was read, for the eye and for an analysis.
            let turned = await Self.turned(data, right: result?.quarterTurns ?? 0)
            guard edition == self.edition else { return nil }
            if let turned, let image = UIImage(data: turned) {
                (self.data, self.image) = (turned, image)
                self.edition += 1
                reading = result?.upright()
            } else {
                reading = result
            }
            isReading = false
            return reading
        }
    }
}

private extension NormalizedRect {
    /// The box of a line ends at its letters. A little more hides the tops and tails as well.
    nonisolated var widened: NormalizedRect {
        let margin = height * 0.35, left = max(0, x - margin), top = max(0, y - margin)
        return NormalizedRect(x: left, y: top, width: min(1, maxX + margin) - left, height: min(1, maxY + margin) - top)
    }
}

/// The pictures of one message, small, in the order they were taken. A tap opens one to compare or change.
struct PictureStrip: View {
    let pictures: [Picture]
    /// Only while the message is not sent yet.
    var onRemove: ((Picture) -> Void)?
    let onChanged: () -> Void
    @State private var opened: Picture?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.s) {
                ForEach(Array(pictures.enumerated()), id: \.element.id) { index, picture in
                    Button { opened = picture } label: {
                        Image(uiImage: picture.image)
                            .resizable().scaledToFill()
                            .frame(width: 72, height: 88)
                            .clipShape(.rect(cornerRadius: Radius.control))
                            .overlay { if picture.isReading { ProgressView().tint(Theme.paper) } }
                            .overlay { RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Theme.hairline) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("picture.number", index + 1, pictures.count))
                    .accessibilityHint(tr("picture.openHint"))
                    .accessibilityIdentifier("picture.\(picture.id)")
                }
            }
        }
        .scrollIndicators(.hidden)
        .fullScreenCover(item: $opened) { picture in
            PictureEditor(picture: picture, onRemove: onRemove.map { remove in { remove(picture) } }, onChanged: onChanged)
        }
    }
}
