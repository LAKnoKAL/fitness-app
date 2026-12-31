import CoreGraphics
import Foundation
import ImageIO
import TrackerDomain
import Vision

/// Reads text and barcodes on the device with Apple Vision. Nothing is uploaded.
public struct VisionRecognizer: ImageRecognizing {
    /// Packaging and menus here mix these. Only languages the device supports are used.
    private static let preferred = ["uk-UA", "en-US", "pl-PL"]

    public init() {}

    public func supportedLanguages() -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? []
    }

    public func recognize(_ image: Data, id: String) async throws -> RecognizedImage {
        let languages = Self.preferred.filter(Set(supportedLanguages()).contains)
        // Vision blocks its thread, so it gets a queue of its own.
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try Self.read(image, id: id, languages: languages) })
            }
        }
    }

    private static func read(_ data: Data, id: String, languages: [String]) throws -> RecognizedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw RecognitionError.notAPicture }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let tag = (properties?[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init) ?? .up

        var lines: [RecognizedLine] = []
        for tile in tiles(of: image, orientation: tag) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            // Correction turns unusual product names and unit suffixes into dictionary words.
            request.usesLanguageCorrection = false
            if !languages.isEmpty { request.recognitionLanguages = languages }
            try VNImageRequestHandler(cgImage: tile.image, orientation: tag).perform([request])
            for observation in request.results ?? [] {
                guard let best = observation.topCandidates(1).first else { continue }
                let line = RecognizedLine(
                    text: best.string, confidence: Double(best.confidence), box: tile.place(observation.boundingBox)
                )
                // The overlap between tiles is read twice.
                if !lines.contains(where: { $0.repeats(line) }) { lines.append(line) }
            }
        }

        let barcodes = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: image, orientation: tag).perform([barcodes])
        var seen: Set<String> = []
        let codes = (barcodes.results ?? []).compactMap { result -> RecognizedBarcode? in
            guard let payload = result.payloadStringValue, seen.insert(payload).inserted else { return nil }
            return RecognizedBarcode(payload: payload, symbology: result.symbology.rawValue)
        }
        return RecognizedImage(id: id, lines: lines.sorted { ($0.box.y, $0.box.x) < ($1.box.y, $1.box.x) }, barcodes: codes)
    }

    // MARK: Long screenshots

    private struct Tile {
        let image: CGImage
        /// Vertical share of the whole picture this tile covers, from the top.
        let top: Double
        let height: Double

        /// Vision counts from the bottom left of the tile. Lines are stored from the top left of the picture.
        func place(_ box: CGRect) -> TrackerDomain.NormalizedRect {
            TrackerDomain.NormalizedRect(x: box.minX, y: top + (1 - box.maxY) * height, width: box.width, height: box.height * height)
        }
    }

    /// Vision shrinks its input, which makes small print on a long screenshot unreadable. Tall pictures are
    /// read in overlapping parts instead.
    private static func tiles(of image: CGImage, orientation: CGImagePropertyOrientation) -> [Tile] {
        let width = Double(image.width), height = Double(image.height)
        guard orientation == .up, height > width * 2.4 else { return [Tile(image: image, top: 0, height: 1)] }
        let length = width * 1.8, step = width * 1.5
        var result: [Tile] = []
        var top = 0.0
        while true {
            let part = min(length, height - top)
            if let crop = image.cropping(to: CGRect(x: 0, y: top, width: width, height: part)) {
                result.append(Tile(image: crop, top: top / height, height: Double(crop.height) / height))
            }
            if top + length >= height { return result }
            top += step
        }
    }
}

public enum RecognitionError: Error, Sendable { case notAPicture }

private extension RecognizedLine {
    /// Same words at the same place.
    func repeats(_ other: RecognizedLine) -> Bool {
        abs(box.midY - other.box.midY) < max(box.height, other.box.height) * 0.6
            && abs(box.midX - other.box.midX) < 0.06 && (text == other.text || text.contains(other.text) || other.text.contains(text))
    }
}
