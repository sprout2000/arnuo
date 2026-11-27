import AppKit
import Testing
@testable import Bizen

/// 編集画面の、画像の置き方とマークアップの位置の換算
@Suite("Edit view layout")
struct EditViewLayoutTests {
    private func isClose(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < 0.0001 && abs(a.y - b.y) < 0.0001
    }

    private func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        isClose(a.origin, b.origin) && abs(a.width - b.width) < 0.0001 && abs(a.height - b.height) < 0.0001
    }

    // MARK: - 画像を表示領域に収める

    @Test("横長の画像は、幅いっぱいにして上下の真ん中に置く")
    func fitWideImage() {
        let rect = EditPreview.fittedRect(CGSize(width: 400, height: 200),
                                          in: CGRect(x: 0, y: 0, width: 300, height: 300))
        #expect(isClose(rect, CGRect(x: 0, y: 75, width: 300, height: 150)))
    }

    @Test("縦長の画像は、高さいっぱいにして左右の真ん中に置く")
    func fitTallImage() {
        let rect = EditPreview.fittedRect(CGSize(width: 200, height: 400),
                                          in: CGRect(x: 0, y: 0, width: 300, height: 300))
        #expect(isClose(rect, CGRect(x: 75, y: 0, width: 150, height: 300)))
    }

    @Test("余白を取った領域でも、その中の真ん中に置く（小さな画像は拡大して収める）")
    func fitInsetArea() {
        let area = CGRect(x: 0, y: 0, width: 548, height: 448).insetBy(dx: 24, dy: 24)   // 500 × 400
        let rect = EditPreview.fittedRect(CGSize(width: 100, height: 100), in: area)
        #expect(isClose(rect, CGRect(x: 74, y: 24, width: 400, height: 400)))
    }

    @Test("大きさのない画像や領域では、何も置かない")
    func fitEmpty() {
        #expect(EditPreview.fittedRect(.zero, in: CGRect(x: 0, y: 0, width: 300, height: 300)) == .zero)
        #expect(EditPreview.fittedRect(CGSize(width: 100, height: 100), in: .zero) == .zero)
    }

    // MARK: - マークアップの位置の換算

    @Test("切り抜いていないときは、画像の中の割合を、そのまま画面の画像の位置に換算する")
    func mappingWithoutCrop() {
        let mapping = MarkupMapping(imageRect: CGRect(x: 100, y: 50, width: 400, height: 300),
                                    crop: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(isClose(mapping.viewPoint(CGPoint(x: 0, y: 0)), CGPoint(x: 100, y: 50)))
        #expect(isClose(mapping.viewPoint(CGPoint(x: 1, y: 1)), CGPoint(x: 500, y: 350)))
        #expect(isClose(mapping.viewPoint(CGPoint(x: 0.5, y: 0.5)), CGPoint(x: 300, y: 200)))
    }

    @Test("切り抜いているときは、切り抜いた範囲が画面の画像いっぱいになるように換算する")
    func mappingWithCrop() {
        // 右半分だけを表示している
        let mapping = MarkupMapping(imageRect: CGRect(x: 100, y: 50, width: 400, height: 300),
                                    crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        #expect(isClose(mapping.viewPoint(CGPoint(x: 0.5, y: 0)), CGPoint(x: 100, y: 50)))
        #expect(isClose(mapping.viewPoint(CGPoint(x: 0.75, y: 0.5)), CGPoint(x: 300, y: 200)))
        // 画面の位置から画像の中の位置へ戻すと、元に戻る
        #expect(isClose(mapping.imagePoint(CGPoint(x: 300, y: 200)), CGPoint(x: 0.75, y: 0.5)))
        #expect(isClose(mapping.imagePoint(mapping.viewPoint(CGPoint(x: 0.6, y: 0.3))), CGPoint(x: 0.6, y: 0.3)))
    }

    @Test("線の太さに使う、切り抜く前の画像の長い辺の画面上の長さ")
    func longestSide() {
        let cropped = MarkupMapping(imageRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                                    crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        #expect(abs(cropped.longestSide - 800) < 0.0001)   // 切り抜く前の幅は 400 ÷ 0.5
        let whole = MarkupMapping(imageRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                                  crop: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(abs(whole.longestSide - 400) < 0.0001)
    }

    @Test("「トリミングと回転」のタブでは画像全体を、ほかのタブでは切り抜いた範囲を表示する")
    @MainActor
    func displayedCropPerTab() throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.settings.crop = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6)
        session.tab = .crop
        #expect(session.displayedCrop == CGRect(x: 0, y: 0, width: 1, height: 1))
        for tab in [EditTab.adjust, .filter, .markup, .background] {
            session.tab = tab
            #expect(session.displayedCrop == CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6))
        }
    }
}
