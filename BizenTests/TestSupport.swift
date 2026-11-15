import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import Bizen

/// テスト用の一時フォルダ。テストごとに新しく作り、終わったら消す
final class TemporaryFolder {
    let url: URL
    /// フォルダを消す直前に呼ぶ後片付け（画像を開いていた ViewerModel を閉じるなど）
    var beforeRemoval: (() -> Void)?

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("BizenTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        // 先に画像を閉じてフォルダの見張りをやめてから、フォルダを消す
        // （逆の順だと、見張りが「画像が見つかりません」の警告を出してしまう）
        beforeRemoval?()
        try? FileManager.default.removeItem(at: url)
    }

    /// このフォルダの画像を開く model を、フォルダを消す前に閉じるようにする
    func closesBeforeRemoval(_ model: ViewerModel) {
        beforeRemoval = { [model] in model.close() }
    }

    /// フォルダの中のファイルの URL
    func file(_ name: String) -> URL {
        url.appendingPathComponent(name)
    }

    /// 単色の画像ファイルを作る
    /// - Parameters:
    ///   - type: 保存する形式（.png、.jpeg など）
    ///   - orientation: EXIF の向き（1〜8）。JPEG のときだけ記録される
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

    /// 左半分が赤、右半分が青の PNG ファイルを作る（回した向きを確かめる用）
    @discardableResult
    func writeSplitImage(_ name: String, width: Int = 40, height: Int = 20) throws -> URL {
        let url = file(name)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw TestError.cannotCreateImage
        }
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw TestError.cannotCreateImage
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw TestError.cannotCreateImage }
        return url
    }

    /// 複数の大きさの画像が入った ICO ファイルを作る
    @discardableResult
    func writeIcon(_ name: String, sizes: [Int]) throws -> URL {
        let url = file(name)
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.ico.identifier as CFString, sizes.count, nil) else {
            throw TestError.cannotCreateImage
        }
        for size in sizes {
            CGImageDestinationAddImage(destination, try TestImage.make(width: size, height: size), nil)
        }
        guard CGImageDestinationFinalize(destination) else { throw TestError.cannotCreateImage }
        return url
    }

    /// 文字だけのファイルを作る
    @discardableResult
    func writeText(_ name: String, _ text: String, encoding: String.Encoding = .utf8) throws -> URL {
        let url = file(name)
        guard let data = text.data(using: encoding) else { throw TestError.cannotCreateFile }
        try data.write(to: url)
        return url
    }

    /// サブフォルダを作る
    @discardableResult
    func makeFolder(_ name: String) throws -> URL {
        let url = file(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum TestImage {
    /// 単色の CGImage を作る
    static func make(width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw TestError.cannotCreateImage
        }
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw TestError.cannotCreateImage }
        return image
    }
}

enum TestError: Error {
    case cannotCreateImage
    case cannotCreateFile
}

/// 最小限の SVG
let minimalSVG = """
<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>
"""
