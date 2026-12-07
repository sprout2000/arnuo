import Foundation
import Combine

/// 現在の縮尺（1 = 100%）と、その最小（フィット）・最大値
@MainActor
final class ZoomState: ObservableObject {
    @Published var scale: CGFloat = 1
    @Published private(set) var minScale: CGFloat = 1
    @Published private(set) var maxScale: CGFloat = 4

    /// 使う人がズームを操作した回数（フルスクリーンの縮尺率の表示を出すきっかけ）
    @Published private(set) var userZoomCount = 0

    func noteUserZoom() {
        userZoomCount += 1
    }

    func update(scale: CGFloat, minScale: CGFloat, maxScale: CGFloat) {
        if self.scale != scale { self.scale = scale }
        if self.minScale != minScale { self.minScale = minScale }
        if self.maxScale != maxScale { self.maxScale = maxScale }
    }
}
