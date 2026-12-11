import CoreGraphics

extension CGSize {
    /// The width and height rounded to integers (pixels). nil for infinity, NaN, values that don't fit in Int, or 0 and below.
    /// Passing such values to Int(_:) crashes the app, so sizes of broken SVGs and the like are converted with this
    var integerPixelSize: (width: Int, height: Int)? {
        guard let width = Int(exactly: self.width.rounded()),
              let height = Int(exactly: self.height.rounded()),
              width > 0, height > 0 else { return nil }
        return (width, height)
    }
}
