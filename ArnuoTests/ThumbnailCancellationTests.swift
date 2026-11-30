import AppKit
import Testing
@testable import Arnuo

/// 見えなくなったサムネイルの読み込みを取りやめること
@MainActor
@Suite("Thumbnail cancellation")
struct ThumbnailCancellationTests {
    @Test("取り消されたら読み込まず、次に頼まれたときに作る")
    func cancelledRequestIsSkipped() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png")
        // ほかのテストのキャッシュと混ざらないよう、更新日時を変えたキーにする
        let modified = Date(timeIntervalSince1970: Double.random(in: 0..<1_000_000_000))

        // メインアクターの Task は、このテストが待つまで始まらないので、始まる前に確実に取り消せる
        let task = Task { await Thumbnailer.thumbnail(for: url, modified: modified) }
        task.cancel()
        #expect(await task.value == nil)

        // 取り消したものはキャッシュに残らず、改めて頼めば作られる
        let thumbnail = await Thumbnailer.thumbnail(for: url, modified: modified)
        #expect(thumbnail != nil)
    }
}
