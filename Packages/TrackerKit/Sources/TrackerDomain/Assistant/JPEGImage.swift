import Foundation

/// A picture that may leave the phone: a JPEG with nothing in it but the picture.
///
/// Encoders add place, time, device, thumbnails and colour profile names on their own, and some files carry
/// a second picture after the first. Only the parts needed to draw the picture are copied here, so no caller
/// can forget to clean it. The orientation tag goes too: draw the picture upright before encoding it.
public struct JPEGImage: Sendable, Hashable {
    public let data: Data
    public let width: Int
    public let height: Int

    /// `nil` when the data is not one complete JPEG.
    public init?(_ encoded: Data) {
        let bytes = [UInt8](encoded)
        guard bytes.starts(with: [0xFF, Marker.start]) else { return nil }
        var kept: [UInt8] = [0xFF, Marker.start]
        kept.reserveCapacity(bytes.count)
        var size: (width: Int, height: Int)?
        var hasScan = false
        var position = 2
        func word(at index: Int) -> Int { Int(bytes[index]) * 256 + Int(bytes[index + 1]) }

        while true {
            guard position < bytes.count, bytes[position] == 0xFF else { return nil }
            while position < bytes.count, bytes[position] == 0xFF { position += 1 }
            guard position < bytes.count else { return nil }
            let marker = bytes[position]
            position += 1
            // Anything after the end marker is not part of this picture.
            if marker == Marker.end { break }

            guard Marker.startsSegment(marker), position + 2 <= bytes.count else { return nil }
            let end = position + word(at: position)
            guard end >= position + 2, end <= bytes.count else { return nil }
            if Marker.isFrame(marker) {
                guard size == nil, end >= position + 8 else { return nil }
                size = (width: word(at: position + 5), height: word(at: position + 3))
            }
            if Marker.isNeededToDraw(marker) {
                kept += [0xFF, marker]
                kept += bytes[position..<end]
            }
            position = end

            if marker == Marker.scan {
                hasScan = true
                let start = position
                while position + 1 < bytes.count,
                      bytes[position] != 0xFF || Marker.isInsideScan(bytes[position + 1]) { position += 1 }
                kept += bytes[start..<position]
            }
        }
        guard hasScan, let size, size.width > 0, size.height > 0 else { return nil }
        data = Data(kept + [0xFF, Marker.end])
        width = size.width
        height = size.height
    }

    private enum Marker {
        static let start: UInt8 = 0xD8
        static let end: UInt8 = 0xD9
        static let scan: UInt8 = 0xDA
        /// Says how colours are coded. Without it some pictures come out inverted.
        static let adobe: UInt8 = 0xEE

        /// Lower values are reserved, and restart or start markers have no place between segments.
        static func startsSegment(_ marker: UInt8) -> Bool { marker >= 0xC0 && !(0xD0...0xD8).contains(marker) }

        /// C4, C8 and CC share the range with the frame headers but describe tables.
        static func isFrame(_ marker: UInt8) -> Bool {
            (0xC0...0xCF).contains(marker) && ![0xC4, 0xC8, 0xCC].contains(marker)
        }

        /// Frames, coding and quantisation tables, scans and restart intervals.
        static func isNeededToDraw(_ marker: UInt8) -> Bool {
            (0xC0...0xCF).contains(marker) || (0xDA...0xDD).contains(marker) || marker == adobe
        }

        /// Escaped FF bytes and restart markers belong to the picture data around them.
        static func isInsideScan(_ next: UInt8) -> Bool { next == 0 || (0xD0...0xD7).contains(next) }
    }
}
