import CoreGraphics
import Foundation
import ImageIO
import TrackerDomain
import UniformTypeIdentifiers

/// Redraws pictures so that only pixels survive: upright, smaller, and without place, time or device data.
public enum ImagePreparation {
    /// Longest side. Enough for small print on a label, small enough for the Share extension's memory limit.
    public static let defaultPixelLimit = 2400
    /// Pixels of a long screenshot. By its longest side alone the text would shrink until nobody can read it.
    static let tallPicturePixels = 8_000_000.0
    static let tallPictureAspect = 2.4

    /// Upright JPEG without metadata. `nil` when the data is not a picture. `maxPixels` limits the longest side;
    /// without it the limit follows from the shape of the picture.
    public static func upright(_ data: Data, maxPixels: Int? = nil, quality: Double = 0.85) -> Data? {
        thumbnail(CGImageSourceCreateWithData(data as CFData, noCache), maxPixels: maxPixels).flatMap { jpeg($0, quality: quality) }
    }

    /// Reads from a file without loading the original into memory, for the Share extension.
    public static func upright(contentsOf url: URL, maxPixels: Int? = nil, quality: Double = 0.85) -> Data? {
        thumbnail(CGImageSourceCreateWithURL(url as CFURL, noCache), maxPixels: maxPixels).flatMap { jpeg($0, quality: quality) }
    }

    /// The sharpest version that fits into a limit in bytes, for sending. `nil` when the data is not a picture.
    public static func upright(_ data: Data, maxBytes: Int) -> Data? {
        let attempts: [(side: Int?, quality: Double)] = [(nil, 0.85), (nil, 0.6), (2000, 0.7), (1500, 0.7), (1000, 0.6), (600, 0.5)]
        return attempts.lazy.compactMap { upright(data, maxPixels: $0.side, quality: $0.quality) }.first { $0.count <= maxBytes }
    }

    /// Longest side a picture of this size may keep.
    static func pixelLimit(width: Double, height: Double) -> Int {
        let long = max(width, height), short = min(width, height)
        guard short > 0, long / short > tallPictureAspect else { return defaultPixelLimit }
        return Int(max(Double(defaultPixelLimit), min(long, (tallPicturePixels * long / short).squareRoot())))
    }

    /// Keeps one area. The rest of the picture is gone from the result, not hidden.
    public static func cropped(_ data: Data, to area: NormalizedRect, quality: Double = 0.9) -> Data? {
        guard let image = decoded(data) else { return nil }
        let rect = pixels(area, in: image)
        guard rect.width >= 1, rect.height >= 1, let part = image.cropping(to: rect) else { return nil }
        return jpeg(part, quality: quality)
    }

    /// Paints areas over and encodes again, so what was underneath cannot be recovered.
    public static func redacted(_ data: Data, areas: [NormalizedRect], quality: Double = 0.9) -> Data? {
        guard let image = decoded(data) else { return nil }
        return drawn(width: image.width, height: image.height) { context in
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for area in areas {
                let rect = pixels(area, in: image)
                // Core Graphics counts from the bottom.
                context.fill(CGRect(x: rect.minX, y: Double(image.height) - rect.maxY, width: rect.width, height: rect.height))
            }
        }.flatMap { jpeg($0, quality: quality) }
    }

    public static func rotatedRight(_ data: Data, quality: Double = 0.9) -> Data? {
        guard let image = decoded(data) else { return nil }
        return drawn(width: image.height, height: image.width) { context in
            context.translateBy(x: 0, y: Double(image.width))
            context.rotate(by: -.pi / 2)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }.flatMap { jpeg($0, quality: quality) }
    }

    // MARK: Pixels

    private static var noCache: CFDictionary { [kCGImageSourceShouldCache: false] as CFDictionary }

    private static func thumbnail(_ source: CGImageSource?, maxPixels: Int?) -> CGImage? {
        guard let source, CGImageSourceGetCount(source) > 0 else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, noCache) as? [CFString: Any]
        let maxPixels = maxPixels ?? pixelLimit(
            width: properties?[kCGImagePropertyPixelWidth] as? Double ?? 0,
            height: properties?[kCGImagePropertyPixelHeight] as? Double ?? 0
        )
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    private static func decoded(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    private static func pixels(_ area: NormalizedRect, in image: CGImage) -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return CGRect(
            x: area.x * whole.width, y: area.y * whole.height, width: area.width * whole.width, height: area.height * whole.height
        ).integral.intersection(whole)
    }

    private static func drawn(width: Int, height: Int, _ draw: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        // Transparent screenshots would otherwise turn black.
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return context.makeImage()
    }

    private static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        // Drawing once more drops alpha and any profile that came with the original.
        guard let flat = drawn(width: image.width, height: image.height, { context in
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }) else { return nil }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
    }
}
