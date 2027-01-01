import CoreImage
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
        guard let image = upright(data) else { throw RecognitionError.notAPicture }
        var page = PageReader(image, turns: 0, languages: languages)
        try page.readWhole()
        let turns = page.missingTurns
        if turns != 0 {
            page = PageReader(image, turns: turns, languages: languages)
            try page.readWhole()
        }
        try page.readWhatWasMissed()
        try page.findLeaningOutlines()

        let barcodes = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([barcodes])
        var seen: Set<String> = []
        let codes = (barcodes.results ?? []).compactMap { result -> RecognizedBarcode? in
            guard let payload = result.payloadStringValue, seen.insert(payload).inserted else { return nil }
            return RecognizedBarcode(payload: payload, symbology: result.symbology.rawValue)
        }
        return RecognizedImage(id: id, lines: page.recognized(), barcodes: codes, quarterTurns: turns == 0 ? nil : turns)
    }

    /// The pixels the way the person sees them.
    private static func upright(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard let tag = properties?[kCGImagePropertyOrientation] as? UInt32, tag != CGImagePropertyOrientation.up.rawValue,
              let width = properties?[kCGImagePropertyPixelWidth] as? Int, let height = properties?[kCGImagePropertyPixelHeight] as? Int
        else { return CGImageSourceCreateImageAtIndex(source, 0, nil) }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ] as CFDictionary)
    }
}

public enum RecognitionError: Error, Sendable { case notAPicture }

/// Reads one picture as if it were turned to the right by some quarters, in as many looks as its print needs.
/// All places in here are shares of the turned picture.
private struct PageReader {
    typealias Rect = TrackerDomain.NormalizedRect

    /// Something Vision found, a line or only the outline of one.
    private struct Find {
        let box: Rect
        let slope: Double
        /// Too few characters stand on the line to tell its direction, as in "5 g". Only for outlines.
        var isLevelUnknown = false
        var text = "", confidence = 0.0

        /// Height of the letters. The box of a sloping line is taller.
        var letters: Double { max(box.height - abs(slope) * box.width, box.height / 4) }

        func covers(_ other: Find) -> Bool {
            let x = other.box.midX
            return x >= box.x && x <= box.maxX && abs(other.box.midY - box.midY - slope * (x - box.midX)) < letters / 2
        }
    }

    private let image: CGImage
    private let turns: Int
    private let languages: [String]
    /// Pixels of the turned picture.
    private let width: Double, height: Double
    private var lines: [Find] = []
    private var outlines: [Find] = []
    /// Letters by the quarter turn they still need.
    private var letters = [0, 0, 0, 0]

    init(_ image: CGImage, turns: Int, languages: [String]) {
        self.image = image
        self.turns = turns
        self.languages = languages
        let isSideways = turns % 2 == 1
        width = Double(isSideways ? image.height : image.width)
        height = Double(isSideways ? image.width : image.height)
    }

    /// Quarter turns to the right that most of the text needs to stand upright.
    var missingTurns: Int {
        let all = letters.reduce(0, +)
        return (1...3).first { letters[$0] >= 6 && letters[$0] * 2 > all } ?? 0
    }

    /// Lines from top to bottom, with their boxes where the picture itself has them.
    func recognized() -> [RecognizedLine] {
        let slopes = slopes()
        return zip(lines, slopes).map { line, slope in
            (top: line.box.y - (slope ?? 0) * line.box.midX, x: line.box.x, line: RecognizedLine(
                text: inPageAlphabet(line.text), confidence: line.confidence, box: line.box.turned(right: -turns), slope: slope
            ))
        }.sorted { ($0.top, $0.x) < ($1.top, $1.x) }.map(\.line)
    }

    /// The characters of a text stand on one line, and their boxes show its direction within a fraction of a degree. The
    /// corners after reading are off by a few degrees and serve only where hardly any characters were found, as in a blur.
    private func slopes() -> [Double?] {
        let found = lines.map { line in outlines.filter(line.covers) }
        let isBlurred = found.filter(\.isEmpty).count * 3 > found.count * 2
        return zip(lines, found).map { line, all in
            let parts = all.filter { !$0.isLevelUnknown }
            if !all.isEmpty, parts.isEmpty { return nil }
            let weights = parts.map { $0.box.width * $0.box.width }
            if parts.isEmpty { return isBlurred ? line.slope : nil }
            return zip(parts, weights).map { $0.slope * $1 }.reduce(0, +) / weights.reduce(0, +)
        }
    }

    // MARK: Looks

    /// Vision shrinks its input, which makes small print on a long screenshot unreadable. Tall pictures are read in
    /// overlapping parts instead.
    mutating func readWhole() throws {
        guard height > width * 2.4 else { return try look(at: Rect(x: 0, y: 0, width: 1, height: 1)) }
        let length = width * 1.8 / height, step = width * 1.5 / height
        var top = 0.0
        while true {
            try look(at: Rect(x: 0, y: top, width: 1, height: min(length, 1 - top)))
            if top + length >= 1 { return }
            top += step
        }
    }

    /// Single words and numbers in small print get lost next to everything else in a photo, although their outlines are
    /// still found. Such places are read once more from so near that the letters are large in view.
    mutating func readWhatWasMissed() throws {
        let heights = (outlines.isEmpty ? lines : outlines).map { $0.letters * height }.sorted()
        guard !heights.isEmpty else { return }
        let print = max(heights[heights.count / 2], 10), share = print / max(width, height)
        let outlined = lines.filter { line in outlines.contains(where: line.covers) }.count
        // In the smallest print and in a blurred picture outlines get lost as well, so everything is read again.
        if share < 0.011 || (share < 0.02 && outlined * 3 < lines.count * 2) { try readAll(print) }
        var looks = 0
        // What stays unread from one distance is often read from another.
        for letters in [32.0, 18] {
            var open = outlines.filter { outline in
                outline.letters * height >= 8 && !lines.contains { $0.covers(outline) }
            }.map(\.box)
            let side = max(print * letters, 300), margin = print * 1.5
            while looks < 8, let first = open.min(by: { $0.y < $1.y }) {
                looks += 1
                let band = open.filter { $0.maxY * height <= first.y * height + side - 2 * margin }
                let left = min(band.map(\.x).min() ?? 1, first.x) * width - margin
                let area = area(from: (max(left, first.maxX * width + margin - side), first.y * height - margin), side: side)
                try look(at: area)
                open.removeAll { box in
                    box == first || box.x >= area.x && box.maxX <= area.maxX && box.y >= area.y && box.maxY <= area.maxY
                }
            }
        }
    }

    /// Overlapping squares over everything that looks like text.
    private mutating func readAll(_ print: Double) throws {
        let boxes = (lines + outlines).map(\.box), margin = print * 6
        let left = max((boxes.map(\.x).min() ?? 0) * width - margin, 0), right = min((boxes.map(\.maxX).max() ?? 1) * width + margin, width)
        let top = max((boxes.map(\.y).min() ?? 0) * height - margin, 0), bottom = min((boxes.map(\.maxY).max() ?? 1) * height + margin, height)
        let side = max(print * 32, 400, max(right - left, bottom - top) / 2.6)
        /// Where the squares start, evenly spread. A word at the edge of one is whole in the next.
        func starts(_ from: Double, _ to: Double) -> [Double] {
            let count = max(Int(((to - from - margin) / (side - margin)).rounded(.up)), 1)
            return (0..<count).map { count == 1 ? from : from + (to - from - side) * Double($0) / Double(count - 1) }
        }
        for y in starts(top, bottom) { for x in starts(left, right) { try look(at: area(from: (x, y), side: side)) } }
    }

    /// A square of so many pixels, moved until it lies inside the picture.
    private func area(from corner: (x: Double, y: Double), side: Double) -> Rect {
        let x = min(max(corner.x, 0), max(width - side, 0)), y = min(max(corner.y, 0), max(height - side, 0))
        return Rect(x: x / width, y: y / height, width: min(side, width) / width, height: min(side, height) / height)
    }

    /// The detector of outlines overlooks short words that lean by more than a few degrees, such as the prices at the side of
    /// a can. In the same picture turned a little they are level.
    mutating func findLeaningOutlines() throws {
        guard lines.contains(where: { line in !outlines.contains(where: line.covers) }) else { return }
        let whole = CIImage(cgImage: image).oriented(Self.orientations[turns])
        for angle in [-5.0, 5] {
            let turn = CGAffineTransform(translationX: width / 2, y: height / 2).rotated(by: angle * .pi / 180)
                .translatedBy(x: -width / 2, y: -height / 2)
            let leaning = whole.clampedToExtent().transformed(by: turn).cropped(to: whole.extent), shapes = VNDetectTextRectanglesRequest()
            shapes.reportCharacterBoxes = true
            try VNImageRequestHandler(ciImage: leaning).perform([shapes])
            let back = turn.inverted()
            for seen in shapes.results ?? [] {
                // Where the feet of the characters stand in the picture itself.
                let slope = Self.slope((seen.characterBoxes ?? []).map { box in
                    let foot = CGPoint(x: (box.bottomLeft.x + box.bottomRight.x) / 2 * width, y: box.bottomLeft.y * height).applying(back)
                    return Foot(x: foot.x / width, y: 1 - foot.y / height, height: box.boundingBox.height)
                })
                let middle = CGPoint(x: seen.boundingBox.midX * width, y: seen.boundingBox.midY * height).applying(back)
                let size = seen.boundingBox.size
                let outline = Find(box: Rect(
                    x: middle.x / width - size.width / 2, y: 1 - middle.y / height - size.height / 2, width: size.width, height: size.height
                ), slope: slope ?? 0, isLevelUnknown: slope == nil)
                // Whatever was found in the picture itself was measured better.
                if !outlines.contains(where: { $0.covers(outline) || outline.covers($0) }) { outlines.append(outline) }
            }
        }
    }

    private static let orientations: [CGImagePropertyOrientation] = [.up, .right, .down, .left]

    private static let twins = Dictionary(uniqueKeysWithValues: zip("aceiopxyABCEHIKMOPTXY", "асеіорхуАВСЕНІКМОРТХУ"))

    /// "Соусі" comes back with a Latin "coyc" and looks right, and no search finds it. A word with Cyrillic letters is a Cyrillic
    /// word when every other letter in it has a Cyrillic twin.
    private static func inOneAlphabet(_ text: String) -> String {
        text.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            let letters = word.filter(\.isLetter)
            guard letters.contains(where: isCyrillic), letters.allSatisfy({ isCyrillic($0) || twins[$0] != nil }) else { return String(word) }
            return String(word.map { twins[$0] ?? $0 })
        }.joined(separator: " ")
    }

    private static func isCyrillic(_ letter: Character) -> Bool { letter.unicodeScalars.allSatisfy { (0x0400...0x04FF).contains($0.value) } }

    /// A lone "соусі" may even come back as "coyci" altogether. On a page that is mostly Cyrillic, a line of four letters or more
    /// that all have twins is Cyrillic too. "Cocoa butter" has others, and "BIO" stays as it is.
    private func inPageAlphabet(_ text: String) -> String {
        let letters = text.filter(\.isLetter)
        guard isMostlyCyrillic, letters.count > 3, letters.first?.isLowercase == true, letters.allSatisfy({ Self.twins[$0] != nil }) else { return text }
        return String(text.map { Self.twins[$0] ?? $0 })
    }

    private var isMostlyCyrillic: Bool {
        let all = lines.flatMap { $0.text.filter(\.isLetter) }
        return all.count(where: Self.isCyrillic) * 4 > all.count * 3
    }

    private mutating func look(at area: Rect) throws {
        let stored = area.turned(right: -turns), columns = Double(image.width), rows = Double(image.height)
        let pixels = CGRect(x: stored.x * columns, y: stored.y * rows, width: stored.width * columns, height: stored.height * rows)
            .integral.intersection(CGRect(x: 0, y: 0, width: columns, height: rows))
        guard let part = image.cropping(to: pixels) else { return }
        let view = Rect(
            x: pixels.minX / columns, y: pixels.minY / rows, width: pixels.width / columns, height: pixels.height / rows
        ).turned(right: turns)

        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        // Correction turns unusual product names and unit suffixes into dictionary words.
        text.usesLanguageCorrection = false
        if !languages.isEmpty { text.recognitionLanguages = languages }
        let shapes = VNDetectTextRectanglesRequest()
        shapes.reportCharacterBoxes = true
        try VNImageRequestHandler(cgImage: part, orientation: Self.orientations[turns]).perform([text, shapes])

        /// Direction in pixels, down and to the right.
        func run(_ seen: VNRectangleObservation) -> (across: Double, down: Double) {
            ((seen.topRight.x - seen.topLeft.x) * view.width * width, (seen.topLeft.y - seen.topRight.y) * view.height * height)
        }
        /// Vision counts from the bottom left of the part. Boxes count from the top left of the picture.
        func place(_ box: CGRect) -> Rect {
            Rect(
                x: view.x + box.minX * view.width, y: view.y + (1 - box.maxY) * view.height, width: box.width * view.width,
                height: box.height * view.height
            )
        }
        /// Half of a line at the edge of a part. The next part shows all of it.
        func isCut(_ box: Rect) -> Bool {
            (view.x > 0 && (box.x - view.x) * width < 3) || (view.maxX < 1 && (view.maxX - box.maxX) * width < 3)
                || (view.y > 0 && (box.y - view.y) * height < 3) || (view.maxY < 1 && (view.maxY - box.maxY) * height < 3)
        }
        // Lines of one look are different lines, however alike and close they are. Only another look repeats them.
        var new: [Find] = []
        for seen in text.results ?? [] {
            guard let best = seen.topCandidates(1).first else { continue }
            let run = run(seen), quarters = (Int((atan2(-run.down, run.across) / (.pi / 2)).rounded()) + 4) % 4
            let line = Find(
                // Print along the edge of a pack has no slope to compare.
                box: place(seen.boundingBox), slope: quarters == 0 ? run.down / height / (run.across / width) : 0,
                text: Self.inOneAlphabet(best.string), confidence: Double(best.confidence)
            )
            guard !isCut(line.box) else { continue }
            let count = best.string.filter { $0.isLetter || $0.isNumber }.count
            letters[quarters] += count
            // "0,6 г" alone in view may be read upside down, as "J 9'0".
            if quarters == 0 || count >= 12 { new.append(line) }
        }
        // The nearer look reads better, as long as it saw the whole line.
        for line in lines {
            let same = new.filter { $0.covers(line) || line.covers($0) }
            guard !same.isEmpty else { continue }
            if same.map(\.box.width).reduce(0, +) > line.box.width * 0.6 {
                lines.removeAll { $0.box == line.box }
            } else {
                new.removeAll { found in same.contains { $0.box == found.box } }
            }
        }
        lines += new
        outlines += (shapes.results ?? []).map { seen in
            let slope = Self.slope((seen.characterBoxes ?? []).map { character in
                let box = place(character.boundingBox)
                return Foot(x: box.midX, y: box.maxY, height: box.height)
            })
            return Find(box: place(seen.boundingBox), slope: slope ?? 0, isLevelUnknown: slope == nil)
        }.filter { !isCut($0.box) }
    }

    /// Where a character stands, and how tall it is.
    private struct Foot { let x: Double, y: Double, height: Double }

    /// Slope of the line some characters stand on. `nil` when too few of them do, as in "5 g".
    ///
    /// A "g" or a "у" reaches below that line, and nothing ends above it. In a short text one such tail is a good part of all
    /// feet, so the line is the one through two feet with the most feet on it and the fewest above. A long line may bend, and
    /// its few tails do not change the middle one of all pairs, where a wide pair counts more.
    private static func slope(_ feet: [Foot]) -> Double? {
        guard feet.count > 2, let left = feet.map(\.x).min(), let right = feet.map(\.x).max(), right > left else { return nil }
        var pairs: [(slope: Double, width: Double, from: Foot)] = []
        for (index, a) in feet.enumerated() {
            for b in feet[(index + 1)...] where b.x > a.x { pairs.append(((b.y - a.y) / (b.x - a.x), b.x - a.x, a)) }
        }
        if feet.count > 12 {
            pairs.sort { $0.slope < $1.slope }
            var rest = pairs.map(\.width).reduce(0, +) / 2
            return pairs.first { pair in
                rest -= pair.width
                return rest <= 0
            }?.slope
        }
        let near = feet.map(\.height).sorted()[feet.count / 2] * 0.08
        var best: (score: Double, on: [Foot]) = (0, [])
        for pair in pairs {
            let misses = feet.map { $0.y - pair.from.y - pair.slope * ($0.x - pair.from.x) }
            let on = zip(feet, misses).filter { abs($1) <= near }.map(\.0), above = misses.count { $0 < -near }
            let span = ((on.map(\.x).max() ?? 0) - (on.map(\.x).min() ?? 0)) / (right - left)
            let score = Double(on.count) - 2 * Double(above) + span
            if score > best.score { best = (score, on) }
        }
        let count = Double(best.on.count), x = best.on.map(\.x).reduce(0, +) / count, y = best.on.map(\.y).reduce(0, +) / count
        guard best.on.count > 2, let first = best.on.map(\.x).min(), let last = best.on.map(\.x).max(), last - first > (right - left) * 0.4
        else { return nil }
        let spread = best.on.map { ($0.x - x) * ($0.x - x) }.reduce(0, +)
        return best.on.map { ($0.x - x) * ($0.y - y) }.reduce(0, +) / spread
    }
}
