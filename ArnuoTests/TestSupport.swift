import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// A temporary folder for tests, made fresh for each test and removed afterward
final class TemporaryFolder {
    let url: URL
    /// Cleanup run just before removing the folder (such as closing a ViewerModel that had images open)
    var beforeRemoval: (@MainActor @Sendable () -> Void)?

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArnuoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        // Close the images and stop watching the folder first, then remove the folder
        // (in the reverse order, the watcher would show the "image can't be found" warning)
        guard let beforeRemoval else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        // Closing images happens on the main actor.
        // deinit isn't always called on the main thread (test cleanup may run on a background thread), so
        // on the main thread do it right away, otherwise ask the main actor, and then remove the folder
        let url = url
        if Thread.isMainThread {
            MainActor.assumeIsolated { beforeRemoval() }
            try? FileManager.default.removeItem(at: url)
        } else {
            Task { @MainActor in
                beforeRemoval()
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Makes the model that opens images in this folder close them before the folder is removed
    @MainActor
    func closesBeforeRemoval(_ model: ViewerModel) {
        beforeRemoval = { [model] in model.close() }
    }

    /// The URL of a file in the folder
    func file(_ name: String) -> URL {
        url.appendingPathComponent(name)
    }

    /// Makes a single-color image file
    /// - Parameters:
    ///   - type: The format to save in (.png, .jpeg and so on)
    ///   - orientation: The EXIF orientation (1 to 8). Recorded only for JPEG
    @discardableResult
    func writeImage(_ name: String, width: Int = 40, height: Int = 20,
                    type: UTType = .png, orientation: Int? = nil) throws -> URL {
        let url = file(name)
        let image = try TestImage.make(width: width, height: height)
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, type.identifier as CFString, 1, nil) else {
            throw TestError.cannotCreateImage
        }
        var properties: [CFString: Any] = [:]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw TestError.cannotCreateImage }
        return url
    }

    /// Makes an ICO file with images of several sizes
    @discardableResult
    func writeIcon(_ name: String, sizes: [Int]) throws -> URL {
        try writeImages(name, sizes.map { try TestImage.make(width: $0, height: $0) }, type: .ico)
    }

    /// Writes images into one file of the given type (several for an icon or an animation)
    @discardableResult
    func writeImages(_ name: String, _ images: [CGImage], type: UTType) throws -> URL {
        let url = file(name)
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, type.identifier as CFString, images.count, nil) else {
            throw TestError.cannotCreateImage
        }
        for image in images { CGImageDestinationAddImage(destination, image, nil) }
        guard CGImageDestinationFinalize(destination) else { throw TestError.cannotCreateImage }
        return url
    }

    /// Makes a two-frame APNG (0.1 seconds per frame). loopCount is how many times it plays (0 repeats forever)
    @discardableResult
    func writeAPNG(_ name: String, width: Int = 40, height: Int = 20, loopCount: Int = 0,
                   delay: Double = 0.1) throws -> URL {
        let url = file(name)
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 2, nil) else {
            throw TestError.cannotCreateImage
        }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: loopCount]
        ] as CFDictionary)
        let frame: [CFString: Any] = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: delay]]
        for _ in 0..<2 {
            CGImageDestinationAddImage(destination, try TestImage.make(width: width, height: height),
                                       frame as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw TestError.cannotCreateImage }
        return url
    }

    /// Makes a text-only file
    @discardableResult
    func writeText(_ name: String, _ text: String, encoding: String.Encoding = .utf8) throws -> URL {
        let url = file(name)
        guard let data = text.data(using: encoding) else { throw TestError.cannotCreateFile }
        try data.write(to: url)
        return url
    }

    /// Makes a subfolder
    @discardableResult
    func makeFolder(_ name: String) throws -> URL {
        let url = file(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum TestImage {
    /// Makes a single-color CGImage, or with fill, one colored pixel by pixel: fill(x, y) → (red, green, blue)
    static func make(width: Int, height: Int, colorSpace: CFString = CGColorSpace.sRGB,
                     fill: ((Int, Int) -> (CGFloat, CGFloat, CGFloat))? = nil) throws -> CGImage {
        guard let space = CGColorSpace(name: colorSpace),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw TestError.cannotCreateImage
        }
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let fill {
            for y in 0..<height {
                for x in 0..<width {
                    let (red, green, blue) = fill(x, y)
                    context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
                    context.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        guard let image = context.makeImage() else { throw TestError.cannotCreateImage }
        return image
    }
}

enum TestError: Error {
    case cannotCreateImage
    case cannotCreateFile
}

/// A minimal SVG
let minimalSVG = """
<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>
"""

/// Waits until the edit session's image for display is loaded (up to 5 seconds)
@MainActor
func waitForPreview(_ session: EditSession) async throws {
    for _ in 0..<250 where session.preview == nil {
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(session.preview != nil)
}

/// Writes bytes onto the end of the same file (not a new file swapped in), as an app editing it in place would
func appendInPlace(_ url: URL, _ bytes: Data = Data([1, 2, 3, 4])) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: bytes)
}
