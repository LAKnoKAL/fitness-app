import CoreGraphics
import Foundation
import ImageIO
import Testing
import TrackerDomain
import UniformTypeIdentifiers
@testable import TrackerInbox

private func temporaryInbox() -> SharedInbox {
    SharedInbox(directory: FileManager.default.temporaryDirectory.appending(path: "inbox-" + UUID().uuidString))
}

/// Left half red, right half blue, with an orientation tag and a place, like a phone photo.
private func photo(width: Int = 400, height: Int = 200, orientation: Int = 1) -> Data {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [
        kCGImagePropertyOrientation: orientation,
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 50.45, kCGImagePropertyGPSLatitudeRef: "N"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret note"],
    ] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return data as Data
}

private func properties(_ data: Data) -> [CFString: Any] {
    let source = CGImageSourceCreateWithData(data as CFData, nil)!
    return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
}

/// Average colour of one point, as (red, green, blue).
private func color(_ data: Data, x: Double, y: Double) -> (Int, Int, Int) {
    let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    let px = x * Double(image.width), py = (1 - y) * Double(image.height)
    context.draw(image, in: CGRect(x: -px, y: -py, width: Double(image.width), height: Double(image.height)))
    return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
}

@Suite struct SharedInboxTests {
    /// Its pictures would stay on the phone for good, and nobody could see them.
    @Test func aFolderThatCannotBeReadExpiresToo() throws {
        let inbox = temporaryInbox()
        defer { try? inbox.removeAll() }
        let broken = try inbox.save(text: "зламаний", pictures: [photo(width: 40, height: 40)], at: .now)
        let good = try inbox.save(text: "цілий", pictures: [], at: .now)
        let folder = inbox.directory.appending(path: "Items/" + broken.id.uuidString)
        try Data("{".utf8).write(to: folder.appending(path: "item.json"))
        #expect(try inbox.pending().map(\.id) == [good.id])

        try inbox.removeExpired(before: .now.addingTimeInterval(-3600))
        #expect(FileManager.default.fileExists(atPath: folder.path), "It may still be on its way")
        try inbox.removeExpired(before: .now.addingTimeInterval(3600))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try inbox.pending().isEmpty)
    }

    @Test func savedItemComesBackWithItsPicturesInOrder() throws {
        let inbox = temporaryInbox()
        defer { try? inbox.removeAll() }
        let first = photo(), second = photo(width: 80, height: 80)
        let saved = try inbox.save(text: "  половину \n", pictures: [first, second], at: Date(timeIntervalSince1970: 1_000))
        let pending = try inbox.pending()
        #expect(pending == [saved])
        #expect(pending[0].text == "половину")
        #expect(try inbox.pictures(of: pending[0]) == [first, second])
    }

    @Test func emptyAndOversizedSharesAreRefused() throws {
        let inbox = temporaryInbox()
        defer { try? inbox.removeAll() }
        #expect(throws: SharedInbox.Problem.nothingToSave) { try inbox.save(text: " \n", pictures: [], at: .now) }
        #expect(throws: SharedInbox.Problem.tooManyPictures) {
            try inbox.save(text: nil, pictures: Array(repeating: Data([1]), count: 11), at: .now)
        }
        #expect(try inbox.pending().isEmpty)
    }

    @Test func unfinishedWritesStayInvisibleAndAreCleanedUp() throws {
        let inbox = temporaryInbox()
        defer { try? inbox.removeAll() }
        try inbox.save(text: "a", pictures: [], at: Date(timeIntervalSince1970: 1_000))
        let abandoned = inbox.directory.appending(path: "Unfinished/half")
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: true)
        let broken = inbox.directory.appending(path: "Items/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        #expect(try inbox.pending().count == 1)
        try inbox.removeExpired(before: .now.addingTimeInterval(60))
        #expect(try inbox.pending().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
    }

    @Test func aManifestCannotPointOutsideItsFolder() throws {
        let inbox = temporaryInbox()
        defer { try? inbox.removeAll() }
        let secret = inbox.directory.appending(path: "secret.txt")
        var item = try inbox.save(text: "a", pictures: [], at: .now)
        try Data("private".utf8).write(to: secret)
        item.pictures = ["../../secret.txt"]
        #expect(throws: (any Error).self) { try inbox.pictures(of: item) }
    }

    @Test func inboxIsKeptOutOfBackups() throws {
        let inbox = temporaryInbox()
        defer { try? inbox.removeAll() }
        try inbox.save(text: "a", pictures: [], at: .now)
        let values = try inbox.directory.appending(path: "Items").resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }
}

@Suite struct ImagePreparationTests {
    @Test func preparedPicturesCarryNoMetadata() throws {
        let original = photo()
        #expect(properties(original)[kCGImagePropertyGPSDictionary] != nil)
        for prepared in [
            ImagePreparation.upright(original), ImagePreparation.cropped(original, to: .init(x: 0, y: 0, width: 1, height: 1)),
            ImagePreparation.redacted(original, areas: []), ImagePreparation.rotatedRight(original),
        ] {
            let data = try #require(prepared)
            #expect(properties(data)[kCGImagePropertyGPSDictionary] == nil)
            #expect(data.range(of: Data("secret note".utf8)) == nil)
        }
    }

    @Test func orientationIsAppliedToThePixels() throws {
        // Tag 6: the camera was held upright, so the stored left edge is the top.
        let upright = try #require(ImagePreparation.upright(photo(orientation: 6)))
        let values = properties(upright)
        #expect(values[kCGImagePropertyPixelWidth] as? Int == 200)
        #expect(values[kCGImagePropertyPixelHeight] as? Int == 400)
        #expect((values[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        let top = color(upright, x: 0.5, y: 0.1), bottom = color(upright, x: 0.5, y: 0.9)
        #expect(top.0 > 200 && top.2 < 60)
        #expect(bottom.2 > 200 && bottom.0 < 60)
    }

    @Test func largePicturesShrinkAndSmallOnesDoNotGrow() throws {
        let small = try #require(ImagePreparation.upright(photo(), maxPixels: 100))
        #expect(properties(small)[kCGImagePropertyPixelWidth] as? Int == 100)
        let same = try #require(ImagePreparation.upright(photo(), maxPixels: 4000))
        #expect(properties(same)[kCGImagePropertyPixelWidth] as? Int == 400)
    }

    /// A server takes pictures up to a size, and a sharper one is better than a smaller one.
    @Test func picturesForSendingFitTheLimit() throws {
        let large = photo(width: 3000, height: 2000)
        let sent = try #require(ImagePreparation.upright(large, maxBytes: 60_000))
        #expect(sent.count <= 60_000 && properties(sent)[kCGImagePropertyGPSDictionary] == nil)
        #expect(ImagePreparation.upright(large, maxBytes: 10) == nil)
        #expect(ImagePreparation.upright(Data("text".utf8), maxBytes: 60_000) == nil)
    }

    /// A scrolled menu, 1179 by 8000, keeps lines that can still be read.
    @Test func longScreenshotsKeepTheirWidth() {
        let long = ImagePreparation.pixelLimit(width: 1179, height: 8000)
        #expect(long > 7000 && long * long * 1179 / 8000 <= 8_100_000)
        #expect(ImagePreparation.pixelLimit(width: 1179, height: 3000) == 3000)
        #expect(ImagePreparation.pixelLimit(width: 1179, height: 2556) == ImagePreparation.defaultPixelLimit)
        #expect(ImagePreparation.pixelLimit(width: 4032, height: 3024) == ImagePreparation.defaultPixelLimit)
        #expect(ImagePreparation.pixelLimit(width: 0, height: 0) == ImagePreparation.defaultPixelLimit)
    }

    @Test func croppingRemovesTheRest() throws {
        let right = try #require(ImagePreparation.cropped(photo(), to: .init(x: 0.5, y: 0, width: 0.5, height: 1)))
        #expect(properties(right)[kCGImagePropertyPixelWidth] as? Int == 200)
        let left = color(right, x: 0.1, y: 0.5)
        #expect(left.2 > 200 && left.0 < 60)
    }

    @Test func redactionPaintsOnlyTheChosenArea() throws {
        let covered = try #require(ImagePreparation.redacted(photo(), areas: [.init(x: 0, y: 0, width: 0.5, height: 0.5)]))
        let top = color(covered, x: 0.25, y: 0.2), bottom = color(covered, x: 0.25, y: 0.8)
        #expect(top.0 < 40 && top.1 < 40 && top.2 < 40)
        #expect(bottom.0 > 200)
    }

    @Test func turningRightMovesTheLeftEdgeToTheTop() throws {
        let turned = try #require(ImagePreparation.rotatedRight(photo()))
        #expect(properties(turned)[kCGImagePropertyPixelHeight] as? Int == 400)
        #expect(color(turned, x: 0.5, y: 0.1).0 > 200)
    }

    @Test func textIsNotAPicture() {
        #expect(ImagePreparation.upright(Data("not a picture".utf8)) == nil)
    }
}
