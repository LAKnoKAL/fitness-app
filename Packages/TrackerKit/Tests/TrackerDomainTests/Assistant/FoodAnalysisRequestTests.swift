import Foundation
import Testing
@testable import TrackerDomain

/// Builds small but complete JPEG files byte by byte.
enum SyntheticJPEG {
    static let tables: [UInt8] = [0xFF, 0xDB, 0, 4, 1, 2, 0xFF, 0xC4, 0, 3, 7]
    /// Contains an escaped FF and a restart marker, which are picture data and not the end of it.
    static let scan: [UInt8] = [0xFF, 0xDA, 0, 4, 1, 1, 0x12, 0xFF, 0x00, 0x34, 0xFF, 0xD3, 0x56]

    static func segment(_ marker: UInt8, _ text: String) -> [UInt8] {
        let body = Array(text.utf8)
        return [0xFF, marker, UInt8((body.count + 2) / 256), UInt8((body.count + 2) % 256)] + body
    }

    static func frame(width: Int = 640, height: Int = 480) -> [UInt8] {
        [0xFF, 0xC0, 0, 8, 8, UInt8(height / 256), UInt8(height % 256), UInt8(width / 256), UInt8(width % 256), 1]
    }

    static func file(extra: [UInt8] = [], frame: [UInt8] = frame(), after: [UInt8] = []) -> Data {
        Data([0xFF, 0xD8] + extra + tables + frame + scan + [0xFF, 0xD9] + after)
    }
}

@Suite struct JPEGImageTests {
    private typealias J = SyntheticJPEG

    @Test func everythingButThePictureIsRemoved() throws {
        let extra = J.segment(0xE0, "JFIF") + J.segment(0xE1, "Exif GPS 50.45 30.52") + J.segment(0xE1, "http://ns.adobe.com/xap Olena")
            + J.segment(0xE2, "ICC_PROFILE Olena MacBook") + J.segment(0xE2, "MPF") + J.segment(0xED, "Photoshop Kyiv")
            + J.segment(0xFE, "comment: clinic visit") + J.segment(0xEF, "vendor")
        let image = try #require(JPEGImage(J.file(extra: extra, after: Array(J.file(extra: J.segment(0xE1, "second picture"))))))
        #expect(image.data == J.file(), "Exactly the clean file is left")
        #expect(image.width == 640 && image.height == 480)
        let text = String(decoding: image.data, as: UTF8.self)
        for secret in ["GPS", "Olena", "clinic", "Kyiv", "second"] { #expect(!text.contains(secret)) }
    }

    @Test func colourCodingAndPaddingSurvive() throws {
        let adobe = J.segment(0xEE, "Adobe")
        #expect(JPEGImage(J.file(extra: adobe))?.data == J.file(extra: adobe))
        // Fill bytes before a marker are legal and carry nothing.
        #expect(JPEGImage(J.file(extra: [0xFF, 0xFF]))?.data == J.file())
    }

    @Test func incompleteOrForeignFilesAreRefused() {
        #expect(JPEGImage(Data()) == nil)
        #expect(JPEGImage(Data("not a picture".utf8)) == nil)
        #expect(JPEGImage(Data([0x89, 0x50, 0x4E, 0x47])) == nil, "PNG")
        #expect(JPEGImage(J.file(frame: [])) == nil, "No size")
        #expect(JPEGImage(J.file(frame: J.frame(width: 0))) == nil)
        #expect(JPEGImage(J.file(frame: J.frame() + J.frame(width: 9))) == nil, "Two sizes")
        #expect(JPEGImage(Data([0xFF, 0xD8] + J.tables + J.frame() + [0xFF, 0xD9])) == nil, "No picture inside")
        #expect(JPEGImage(J.file(extra: [0xFF, 0x05, 0, 2])) == nil, "Reserved marker")
        let whole = J.file(extra: J.segment(0xE1, "Exif"))
        for length in 0..<whole.count { #expect(JPEGImage(whole.prefix(length)) == nil, "Cut at \(length)") }
    }

    /// Whatever arrives, it never crashes, and what it accepts is already clean.
    @Test func damagedFilesNeverCrash() {
        var random = AssistantFixture.Generator(99)
        let extra = J.segment(0xE1, "Exif GPS") + J.segment(0xFE, "comment")
        var accepted = 0
        for _ in 0..<4000 {
            var bytes = Array(J.file(extra: extra))
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                bytes[Int.random(in: 0..<bytes.count, using: &random)] = .random(in: 0...255, using: &random)
            }
            guard let image = JPEGImage(Data(bytes)) else { continue }
            accepted += 1
            #expect(JPEGImage(image.data) == image)
        }
        #expect(accepted > 100)
    }
}

@Suite struct FoodAnalysisRequestTests {
    private typealias Fix = AssistantFixture
    private typealias Request = FoodAnalysisRequest

    private func picture(width: Int = 640, height: Int = 480) throws -> JPEGImage {
        try #require(JPEGImage(SyntheticJPEG.file(extra: SyntheticJPEG.segment(0xE1, "Exif GPS"),
                                                  frame: SyntheticJPEG.frame(width: width, height: height))))
    }

    private func object(_ request: Request) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    }

    /// Adding a field to the request is a privacy decision. This list has to be changed on purpose.
    @Test func requestHasNoRoomForAnythingElse() throws {
        let request = try Request(mode: .log, language: .ukrainian, note: "200 г", inputs: [
            .init(id: "img-1", content: .picture(picture())), .init(id: "img-2", content: .text("Masa netto 500 g")),
        ])
        #expect(Mirror(reflecting: request).children.compactMap(\.label) == ["id", "mode", "language", "note", "inputs"])
        #expect(Mirror(reflecting: request.inputs[0]).children.compactMap(\.label) == ["id", "content"])

        let body = try object(request)
        #expect(Set(body.keys) == ["request_id", "mode", "locale", "note", "inputs"])
        #expect(body["request_id"] as? String == request.id.uuidString.lowercased())
        #expect(body["mode"] as? String == "log" && body["locale"] as? String == "uk" && body["note"] as? String == "200 г")
        let inputs = try #require(body["inputs"] as? [[String: String]])
        #expect(inputs[0].keys.sorted() == ["data", "id", "type"] && inputs[0]["type"] == "image_jpeg")
        #expect(inputs[0]["data"].flatMap { Data(base64Encoded: $0) } == SyntheticJPEG.file())
        #expect(inputs[1] == ["id": "img-2", "type": "text", "text": "Masa netto 500 g"])
    }

    @Test func missingNoteIsWrittenAsNull() throws {
        for note in [nil, "", " \n"] {
            let request = try Fix.request(note: note)
            #expect(request.note == nil)
            #expect(try object(request)["note"] is NSNull)
        }
    }

    @Test func limitsAreEnforced() throws {
        func problem(note: String? = nil, _ inputs: [Request.Input]) -> Request.Problem? {
            do {
                _ = try Request(mode: .menu, language: .english, note: note, inputs: inputs)
                return nil
            } catch { return error as? Request.Problem }
        }
        func text(_ id: String, _ text: String = "Борщ") -> Request.Input { .init(id: id, content: .text(text)) }
        #expect(problem([]) == .nothingToSend)
        #expect(problem(note: " ", []) == .nothingToSend)
        #expect(problem(note: "борщ", []) == nil)
        #expect(problem((1...10).map { text("img-\($0)") }) == nil)
        #expect(problem((1...11).map { text("img-\($0)") }) == .tooManyInputs)
        #expect(problem(note: String(repeating: "а", count: 1000), []) == nil)
        #expect(problem(note: String(repeating: "а", count: 1001), []) == .noteTooLong)
        #expect(problem(note: String(repeating: "🍕", count: 501), []) == .noteTooLong, "Counted the way the server counts")
        #expect(problem([text("img-1", " \n")]) == .emptyText(inputID: "img-1"))
        #expect(problem([text("img-1", String(repeating: "а", count: 8000)), text("img-2", String(repeating: "б", count: 8000))]) == nil)
        #expect(problem([text("img-1"), text("img-2", String(repeating: "б", count: 8001))]) == .textTooLong(inputID: "img-2"))
        // Identifiers cannot smuggle a file name, repeat, or pretend to be the note.
        for id in ["", "note", "Olena clinic.jpg", "img_1", "фото", String(repeating: "a", count: 33)] {
            #expect(problem([text(id)]) == .invalidInputID(id))
        }
        #expect(problem([text("img-1"), text("img-1")]) == .invalidInputID("img-1"))
        let wide = try picture(width: 5000, height: 4000)
        #expect(problem([.init(id: "img-1", content: .picture(wide))]) == .pictureTooLarge(inputID: "img-1"))
    }

    @Test func pictureBytesAreLimited() throws {
        /// A valid picture whose scan data has about this many bytes.
        func heavy(_ count: Int) throws -> JPEGImage {
            let scan: [UInt8] = [0xFF, 0xDA, 0, 4, 1, 1] + [UInt8](repeating: 1, count: count)
            return try #require(JPEGImage(Data([0xFF, 0xD8] + SyntheticJPEG.frame() + scan + [0xFF, 0xD9])))
        }
        let limit = Request.Limits.pictureBytes
        #expect(throws: Request.Problem.pictureTooLarge(inputID: "a")) {
            try Request(mode: .log, language: .english, note: nil, inputs: [.init(id: "a", content: .picture(heavy(limit)))])
        }
        let large = try heavy(limit - 100)
        #expect(throws: Request.Problem.picturesTooLarge) {
            try Request(mode: .log, language: .english, note: nil,
                        inputs: (1...6).map { .init(id: "img-\($0)", content: .picture(large)) })
        }
    }

    /// The largest request the app allows still fits into the 16 MB the server reads.
    @Test func largestRequestFitsTheServer() {
        let pictures = (Request.Limits.allPictureBytes + 2) / 3 * 4
        // JSON may write a control character as six bytes.
        let texts = Request.Limits.inputs * Request.Limits.textLength * 6 + Request.Limits.noteLength * 6
        #expect(pictures + texts + 10_000 < 16_000_000)
    }

    @Test func recognisedTextCanReplaceThePicture() throws {
        let recognized = RecognizedImage(id: "img-1", text: "Ryba po grecku\nMasa netto 500 g")
        #expect(Request.Input(recognized) == .init(id: "img-1", content: .text("Ryba po grecku\nMasa netto 500 g")))
    }

    // MARK: Preview

    /// Every value on the wire is something the consent screen shows, apart from the random identifier.
    @Test func previewShowsEverythingThatIsSent() throws {
        let image = try picture()
        let request = try Request(mode: .label, language: .english, note: "200 г", inputs: [
            .init(id: "img-1", content: .picture(image)), .init(id: "img-2", content: .text("Masa netto 500 g")),
        ])
        let preview = OutboundPreview(request: request, provider: Fix.cloud)
        #expect(preview.items == [
            .mode(.label), .language(.english), .note("200 г"), .picture(id: "img-1", image), .text(id: "img-2", "Masa netto 500 g"),
        ])
        var shown: Set<String> = ["image_jpeg", "text"]  // fixed words of the format
        for item in preview.items {
            switch item {
            case .mode(let mode): shown.insert(mode.rawValue)
            case .language(let language): shown.insert(language.rawValue)
            case .note(let text): shown.insert(text)
            case .picture(let id, let picture): shown.formUnion([id, picture.data.base64EncodedString()])
            case .text(let id, let text): shown.formUnion([id, text])
            }
        }
        var body = try object(request)
        #expect(body.removeValue(forKey: "request_id") as? String == request.wireID)
        for value in body.values {
            for text in (value as? [[String: String]])?.flatMap(\.values) ?? [value as? String ?? "?"] {
                #expect(shown.contains(text), "\(text)")
            }
        }
        #expect(preview.byteCount == image.data.count + "200 г".utf8.count + "Masa netto 500 g".utf8.count)
        #expect(preview.provider.recipient == .init(organization: "OpenAI", host: "tracker.example"))
        #expect(preview.provider.retentionDays == 30 && preview.provider.price?.input == "0.10")
    }
}
