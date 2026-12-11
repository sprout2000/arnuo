import CoreGraphics

/// 編集画面の見本（フィルターや背景の扱いごとの小さな画像）を作る段取り。
/// - 作っている途中に頼まれたら、終わってから最新の内容でもう一度作る（スライダーを動かしている間も重くならない）
/// - 前に作ったときと内容（もとにする設定と、範囲を使ったか）が同じなら、作り直さない
@MainActor
final class ThumbnailMaker<Option: Hashable & Sendable> {
    /// 見本を作るのに使う、いまの編集の内容
    struct Content: Sendable {
        /// もとにする画像（表示用に縮めた元の画像）
        let source: SendableImage
        /// 見本ごとに変える項目を除いた、いまの設定
        let base: EditSettings
        /// 写っている人や物の範囲（使わないときは nil）
        let mask: SendableImage?
        /// 自動補正の分析結果（分かっていれば。なければ見本ごとに分析する）
        var enhancement: AutoEnhancement?
    }

    /// いまの編集の内容を返す。まだ作れない（画像を読み込む前など）ときは nil
    private let content: @MainActor () -> Content?
    /// 縮めた画像から、見本を選べるものごとに作る（裏のスレッドで動かす）
    private let render: @Sendable (CGImage, Content) -> [Option: SendableImage]
    /// できた見本を知らせる
    private let publish: @MainActor ([Option: CGImage]) -> Void

    private var isNeeded = false
    private var isMaking = false
    private var made: (settings: EditSettings, hasMask: Bool)?

    init(content: @escaping @MainActor () -> Content?,
         render: @escaping @Sendable (CGImage, Content) -> [Option: SendableImage],
         publish: @escaping @MainActor ([Option: CGImage]) -> Void) {
        self.content = content
        self.render = render
        self.publish = publish
    }

    /// 見本を、いまの編集の内容で作り直す。作っている途中なら、終わってから最新の内容でもう一度作る
    func request() {
        isNeeded = true
        guard !isMaking else { return }
        make()
    }

    private func make() {
        guard isNeeded, let content = content() else { return }
        isNeeded = false
        let hasMask = content.mask != nil
        if let made, made.settings == content.base, made.hasMask == hasMask { return }
        isMaking = true
        let render = render
        let maxPixel = Self.sourcePixels(crop: content.base.crop)
        Task { [weak self] in
            let images = await Task.detached(priority: .utility) { () -> [Option: SendableImage] in
                guard let small = ViewerModel.scaled(content.source.cgImage, maxPixel: maxPixel) else { return [:] }
                return render(small, content)
            }.value
            guard let self else { return }
            self.isMaking = false
            self.made = (content.base, hasMask)
            self.publish(images.mapValues(\.cgImage))
            if self.isNeeded { self.make() }
        }
    }

    /// 見本のもとにする画像の長い辺のピクセル数。
    /// 切り抜いたあとの見本が粗くならないよう、切り抜く範囲が小さいほど大きく縮める前の画像を使う
    private nonisolated static func sourcePixels(crop: CGRect) -> Int {
        let longestCrop = max(crop.width, crop.height, 0.1)
        return Int(min(240 / longestCrop, CGFloat(EditSession.previewPixelLength)))
    }
}
