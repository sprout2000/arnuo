import CoreGraphics

extension CGSize {
    /// 幅と高さを丸めた整数（ピクセル数）。無限大・NaN・Int に収まらない値・0 以下のときは nil。
    /// Int(_:) にこうした値を渡すとアプリが落ちるので、壊れた SVG などの大きさはこれで整数にする
    var integerPixelSize: (width: Int, height: Int)? {
        guard let width = Int(exactly: self.width.rounded()),
              let height = Int(exactly: self.height.rounded()),
              width > 0, height > 0 else { return nil }
        return (width, height)
    }
}
