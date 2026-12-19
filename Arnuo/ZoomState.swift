import Foundation
import Combine

/// The current scale (1 = 100%) and its minimum (fit) and maximum
@MainActor
final class ZoomState: ObservableObject {
    @Published var scale: CGFloat = 1
    @Published private(set) var minScale: CGFloat = 1
    @Published private(set) var maxScale: CGFloat = 4

    /// The scale as a whole percentage, truncated like the zoom level field (1e-6 corrects floating-point error).
    /// The full screen zoom display and the toolbar's zoom menu both show this
    var percent: Int { Int(floor(scale * 100 + 1e-6)) }

    /// How many times the user has zoomed (triggers the full screen zoom level display)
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
