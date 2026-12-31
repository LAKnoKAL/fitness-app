import AppKit
// The letter "Щ" of "Щоденник", drawn as three bars that fill up: food, activity, pills.
func rgb(_ h: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}
func draw(_ name: String, background: NSColor?, full: NSColor, empty: NSColor, out: String) {
    // The App Store refuses an opaque icon that carries an alpha channel.
    let alpha = background == nil ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
    let c = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)!
    if let background { c.setFillColor(background.cgColor); c.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024)) }
    let left: CGFloat = 200, bar: CGFloat = 136, gap: CGFloat = 92, base: CGFloat = 345, foot: CGFloat = 112, top: CGFloat = 840
    for (index, share) in [0.62, 1.0, 0.36].enumerated() {
        let x = left + CGFloat(index) * (bar + gap), height = top - base
        c.setFillColor(empty.cgColor); c.fill(CGRect(x: x, y: base, width: bar, height: height))
        c.setFillColor(full.cgColor); c.fill(CGRect(x: x, y: base, width: bar, height: height * share))
    }
    c.setFillColor(full.cgColor)
    let right = left + 3 * bar + 2 * gap
    c.fill(CGRect(x: left, y: base - foot, width: right - left + 68, height: foot))
    c.fill(CGRect(x: right - 20, y: base - foot - 92, width: 88, height: 92))
    let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out + "/" + name) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(file, c.makeImage()!, nil)
    CGImageDestinationFinalize(file)
}
let out = CommandLine.arguments[1]
draw("icon-light.png", background: rgb(0x1E6B3A), full: .white, empty: rgb(0xFFFFFF, 0.32), out: out)
draw("icon-dark.png", background: rgb(0x0E110F), full: rgb(0x86D197), empty: rgb(0x86D197, 0.28), out: out)
draw("icon-tinted.png", background: nil, full: .white, empty: rgb(0xFFFFFF, 0.32), out: out)
