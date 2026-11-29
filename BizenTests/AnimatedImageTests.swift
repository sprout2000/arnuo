import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// APNG・アニメーション WebP を、ImageIO でコマ送りする画像として見分けること
@Suite("Animated images")
struct AnimatedImageTests {
    /// 2 コマの APNG を作る
    private func writeAPNG(in folder: TemporaryFolder, name: String = "anim.png") throws -> URL {
        let url = folder.file(name)
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 2, nil))
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]
        ] as CFDictionary)
        let frame: [CFString: Any] = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.1]]
        CGImageDestinationAddImage(destination, try TestImage.make(width: 40, height: 20), frame as CFDictionary)
        CGImageDestinationAddImage(destination, try TestImage.make(width: 40, height: 20), frame as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test("2 コマ以上の APNG は、コマ送りする画像として読む")
    func apngIsAnimated() throws {
        let folder = try TemporaryFolder()
        let url = try writeAPNG(in: folder)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CanvasView.hasAnimationFrames(source))
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.isAnimated)
        // 表示の大きさは、最初のコマと同じ
        #expect(decoded.size == CGSize(width: 40, height: 20))
    }

    @Test("1 コマの PNG は、コマ送りしない")
    func stillPNGIsNotAnimated() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("still.png")
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(!decoded.isAnimated)
    }

    @Test("複数の画像が入っていても、ICO や TIFF はコマ送りしない")
    func multiImageFormatsAreNotAnimated() throws {
        let folder = try TemporaryFolder()
        let url = folder.file("pages.tiff")
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.tiff.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(destination, try TestImage.make(width: 10, height: 10), nil)
        CGImageDestinationAddImage(destination, try TestImage.make(width: 10, height: 10), nil)
        #expect(CGImageDestinationFinalize(destination))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(!CanvasView.hasAnimationFrames(source))
    }

    @Test("ImageIO が APNG のコマを順に渡してくれる")
    @MainActor
    func imageIODeliversFrames() async throws {
        let folder = try TemporaryFolder()
        let url = try writeAPNG(in: folder)
        let counter = FrameCounter()
        let status = CGAnimateImageAtURLWithBlock(url as CFURL, nil) { _, _, stop in
            counter.count += 1
            if counter.count >= 2 { stop.pointee = true }
        }
        #expect(status == noErr)
        for _ in 0..<40 where counter.count < 2 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(counter.count >= 2)
    }
}

/// 届いたコマの数を数える（コマはメインキューで届く）
private final class FrameCounter {
    var count = 0
}
