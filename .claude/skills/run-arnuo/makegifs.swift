import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

// Usage: swift makegifs.swift <output folder>
// Test GIFs for animation playback. Per SPEC, Arnuo loops every GIF forever and shows frames under 0.02 s for 0.1 s.
let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

/// Draws one frame: a hue that shifts per frame, a moving bar, fixed color patches, and the frame number with its delay.
func frame(_ i: Int, of n: Int, w: Int, h: Int, delay: Double, transparent: Bool) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let t = CGFloat(i) / CGFloat(n)
    if transparent {
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1))
        let r = CGFloat(min(w, h)) * 0.35
        let cx = CGFloat(w) / 2 + cos(t * 2 * .pi) * r * 0.5
        let cy = CGFloat(h) / 2 + sin(t * 2 * .pi) * r * 0.5
        ctx.fillEllipse(in: CGRect(x: cx - r / 2, y: cy - r / 2, width: r, height: r))
    } else {
        ctx.setFillColor(CGColor(srgbRed: 0.15 + 0.7 * t, green: 0.3, blue: 0.85 - 0.7 * t, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Pure sRGB patches, to spot color shifts. CGColor(srgbRed:) keeps them exact: plain
        // CGColor(red:green:blue:alpha:) is Generic RGB, which drawing converts (red became 255,38,0).
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(1,0,0),(0,1,0),(0,0,1),(1,1,0),(0,1,1),(1,0,1),(1,1,1),(0,0,0)]
        let pw = CGFloat(w) / CGFloat(colors.count)
        for (k, c) in colors.enumerated() {
            ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
            ctx.fill(CGRect(x: CGFloat(k) * pw, y: 0, width: pw, height: CGFloat(h) * 0.15))
        }
        // A bar that moves across the frame, so skipped or stuck frames show.
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: t * CGFloat(w), y: CGFloat(h) * 0.2, width: CGFloat(w) / CGFloat(n), height: CGFloat(h) * 0.1))
    }
    let text = "\(i + 1) / \(n)   \(Int(delay * 1000)) ms"
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, CGFloat(min(w, h)) / 10, nil)
    let attr = NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
    ])
    let line = CTLineCreateWithAttributedString(attr)
    ctx.textPosition = CGPoint(x: CGFloat(w) * 0.05, y: CGFloat(h) * 0.5)
    if transparent {
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        let black = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
        ])
        CTLineDraw(CTLineCreateWithAttributedString(black), ctx)
    } else {
        CTLineDraw(line, ctx)
    }
    return ctx.makeImage()!
}

/// Writes a GIF. loopCount 0 means forever; nil leaves out the NETSCAPE block (plays once).
func write(_ name: String, w: Int, h: Int, delays: [Double], loopCount: Int?, transparent: Bool = false) {
    let url = out.appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, delays.count, nil)!
    var gifProps: [CFString: Any] = [:]
    if let loopCount { gifProps[kCGImagePropertyGIFLoopCount] = loopCount }
    CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: gifProps] as CFDictionary)
    for (i, d) in delays.enumerated() {
        let props: [CFString: Any] = [kCGImagePropertyGIFDictionary: [
            kCGImagePropertyGIFDelayTime: d, kCGImagePropertyGIFUnclampedDelayTime: d]]
        CGImageDestinationAddImage(dest, frame(i, of: delays.count, w: w, h: h, delay: d, transparent: transparent), props as CFDictionary)
    }
    precondition(CGImageDestinationFinalize(dest), "failed: \(name)")
    print("wrote \(name)")
}

/// Writes a large opaque GIF one frame at a time. CGImageDestination keeps every added frame (about
/// 130 MB each at 4000×3000) until Finalize, so `write` peaked at about 8 GB for 60 frames. Here each
/// frame is encoded alone and its blocks are appended to the file, so memory stays at about one frame.
/// Each frame's global color table becomes its local one; every frame is opaque and covers the canvas.
func writeStreaming(_ name: String, w: Int, h: Int, delays: [Double], loopCount: Int) {
    var gif = Data("GIF89a".utf8)
    gif += [UInt8(w & 0xFF), UInt8(w >> 8), UInt8(h & 0xFF), UInt8(h >> 8), 0, 0, 0]   // no global color table
    gif += [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [0x03, 0x01, UInt8(loopCount & 0xFF), UInt8(loopCount >> 8), 0x00]
    for (i, d) in delays.enumerated() {
        autoreleasepool {
            let one = NSMutableData()
            let dest = CGImageDestinationCreateWithData(one, UTType.gif.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, frame(i, of: delays.count, w: w, h: h, delay: d, transparent: false), nil)
            precondition(CGImageDestinationFinalize(dest), "failed: \(name) frame \(i)")
            let b = [UInt8](one as Data)
            let packed = b[10]
            precondition(packed & 0x80 != 0, "\(name) frame \(i): no global color table")
            let tableBits = packed & 0x07, tableEnd = 13 + 3 * (1 << (Int(tableBits) + 1))
            let table = b[13..<tableEnd]
            var o = tableEnd
            // Skip the frame's own extensions: its delay and disposal are written below.
            while b[o] == 0x21 { o += 2; while b[o] != 0 { o += Int(b[o]) + 1 }; o += 1 }
            precondition(b[o] == 0x2C && b[o + 9] & 0x80 == 0, "\(name) frame \(i): unexpected layout")
            let centis = Int((d * 100).rounded())
            gif += [0x21, 0xF9, 0x04, 0x04, UInt8(centis & 0xFF), UInt8(centis >> 8), 0x00, 0x00]   // keep previous frame, no transparency
            gif += b[o..<(o + 9)] + [b[o + 9] | 0x80 | tableBits] + table   // image descriptor, now with a local color table
            o += 10
            let start = o; o += 1   // LZW minimum code size, then data sub-blocks up to a zero-length one
            while b[o] != 0 { o += Int(b[o]) + 1 }
            gif += b[start...o]
        }
    }
    gif.append(0x3B)
    try! gif.write(to: out.appendingPathComponent(name))
    print("wrote \(name)")
}

write("1-infinite-loop.gif", w: 800, h: 600, delays: Array(repeating: 0.1, count: 20), loopCount: 0)
write("2-loopcount-2.gif", w: 800, h: 600, delays: Array(repeating: 0.1, count: 20), loopCount: 3)
write("3-no-loop-block.gif", w: 800, h: 600, delays: Array(repeating: 0.1, count: 20), loopCount: nil)
write("4-uneven-delays.gif", w: 800, h: 600, delays: [0.05, 0.05, 0.5, 0.05, 1.0, 0.02, 0.02, 0.02, 2.0, 0.1], loopCount: 0)
write("5-zero-delay.gif", w: 800, h: 600, delays: Array(repeating: 0.0, count: 20), loopCount: 0)
write("6-transparent.gif", w: 600, h: 600, delays: Array(repeating: 0.08, count: 24), loopCount: 0, transparent: true)
writeStreaming("7-large-4000x3000.gif", w: 4000, h: 3000, delays: Array(repeating: 0.04, count: 60), loopCount: 0)
