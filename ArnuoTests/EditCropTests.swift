import AppKit
import Testing
@testable import Arnuo

/// 編集画面の「トリミングと回転」: 縦横の比と、枠のつまみ
@Suite("Edit crop")
struct EditCropTests {
    private func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.0001 && abs(a.minY - b.minY) < 0.0001
            && abs(a.width - b.width) < 0.0001 && abs(a.height - b.height) < 0.0001
    }

    private let minimum = EditRenderer.minimumCropSize

    // MARK: - つまみ（縦横の比が自由）

    @Test("右下のつまみを動かすと、左上は動かずに大きさが変わる")
    func dragBottomRight() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                              dx: 0.1, dy: 0.1, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)))
    }

    @Test("画像の外にははみ出さない")
    func dragStaysInsideImage() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: true, right: false, top: true, bottom: false,
                                              dx: -0.5, dy: -0.5, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0, y: 0, width: 0.7, height: 0.7)))
    }

    @Test("反対側の辺を越えて縮めても、いちばん小さい大きさで止まる")
    func dragKeepsMinimumSize() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: true, right: false, top: false, bottom: false,
                                              dx: 0.9, dy: 0, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(abs(result.width - minimum) < 0.0001)
        #expect(abs(result.maxX - 0.7) < 0.0001)
    }

    @Test("辺のつまみは、その辺だけを動かす")
    func dragEdgeOnly() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: false, right: false, top: true, bottom: false,
                                              dx: 0.3, dy: -0.1, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0.2, y: 0.1, width: 0.5, height: 0.6)))
    }

    // MARK: - つまみ（縦横の比を決めている）

    @Test("縦横の比を決めていると、角を動かしても比が保たれる")
    func dragKeepsRatio() {
        // 横長（2:1）の画像を正方形に切り抜く。割合では「幅 ÷ 高さ」が 0.5
        let start = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        let result = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                              dx: -0.1, dy: 0, ratio: 1, imageAspect: 2, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0, y: 0, width: 0.4, height: 0.8)))
    }

    @Test("縦横の比を決めていると、画像からはみ出す前に止まる")
    func dragWithRatioStaysInside() {
        let start = CGRect(x: 0.5, y: 0, width: 0.25, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                              dx: 0.5, dy: 0.5, ratio: 1, imageAspect: 2, minimum: minimum)
        #expect(result.maxX <= 1.0001 && result.maxY <= 1.0001)
        #expect(abs(result.width / result.height - 0.5) < 0.0001)
        #expect(result.minX == 0.5 && result.minY == 0)
    }

    // MARK: - 縦横の比の選択（編集中の状態）

    /// 表示用の画像を読み込み終えるまで待つ（縦横の比の計算に、画像の大きさが要る）
    @MainActor
    private func waitForPreview(_ session: EditSession) async throws {
        for _ in 0..<250 where session.preview == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(session.preview != nil)
    }

    @Test("縦横の比を選ぶと、その比のいちばん大きな範囲になり、縦向きにも切り替えられる")
    @MainActor
    func chooseAspectRatios() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("wide.png", width: 400, height: 200), quarterTurns: 0)
        try await waitForPreview(session)

        session.setAspect(.square)
        #expect(isClose(session.settings.crop, CGRect(x: 0.25, y: 0, width: 0.5, height: 1)))

        session.setAspect(.fourThree)
        #expect(isClose(session.settings.crop, CGRect(x: 1.0 / 6.0, y: 0, width: 2.0 / 3.0, height: 1)))

        session.togglePortrait()   // 3:4
        #expect(isClose(session.settings.crop, CGRect(x: 0.3125, y: 0, width: 0.375, height: 1)))

        // 回すと範囲は画像全体に戻り、決めた比（縦向きの 3:4）に合わせ直す。画像は縦長（1:2）になる
        session.rotate(by: 1)
        #expect(isClose(session.settings.crop, CGRect(x: 0, y: 1.0 / 6.0, width: 1, height: 2.0 / 3.0)))

        // 自由にしても、範囲はそのまま
        let before = session.settings.crop
        session.setAspect(.free)
        #expect(session.settings.crop == before)
        #expect(session.currentCropRatio == nil)
    }

    // MARK: - 背景の見本

    @Test("背景の見本を用意すると、少なくとも「そのまま」の見本ができる（人や物が見つかれば、ほかの見本も）")
    @MainActor
    func backgroundThumbnails() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        // 画像を読み込む前に頼んでも、読み込み終えてから作る
        session.prepareBackgroundThumbnails()
        for _ in 0..<500 where session.backgroundThumbnails[.none] == nil || session.subjectState == .detecting {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.backgroundThumbnails[.none] != nil)
        #expect(session.subjectState == .ready || session.subjectState == .notFound)
        #expect(session.settings.background == .none)   // 見本を作っても、編集の内容は変えない
    }

    @Test("背景の見本は、トリミングした範囲で作る（表示している画像と同じ形）")
    @MainActor
    func backgroundThumbnailsFollowCrop() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png", width: 40, height: 20), quarterTurns: 0)
        try await waitForPreview(session)
        session.settings.crop = CGRect(x: 0, y: 0, width: 0.25, height: 1)   // 10 × 20 の縦長
        session.tab = .background
        session.prepareBackgroundThumbnails()
        for _ in 0..<500 {
            if let thumbnail = session.backgroundThumbnails[.none], thumbnail.height > thumbnail.width { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let thumbnail = try #require(session.backgroundThumbnails[.none])
        #expect(thumbnail.height > thumbnail.width)
    }

    @Test("フィルターの見本も、トリミングした範囲で作る")
    @MainActor
    func filterThumbnailsFollowCrop() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png", width: 40, height: 20), quarterTurns: 0)
        try await waitForPreview(session)
        session.settings.crop = CGRect(x: 0, y: 0, width: 0.25, height: 1)   // 10 × 20 の縦長
        session.tab = .filter
        session.scheduleFilterThumbnails()
        for _ in 0..<500 {
            if let thumbnail = session.filterThumbnails[.mono], thumbnail.height > thumbnail.width { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let thumbnail = try #require(session.filterThumbnails[.mono])
        #expect(thumbnail.height > thumbnail.width)
    }
}
