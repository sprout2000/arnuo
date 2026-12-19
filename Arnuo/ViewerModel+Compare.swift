import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Comparing: shows the images checked in the thumbnail strip side by side
extension ViewerModel {
    // MARK: - Compare view

    /// How many images can be compared at once
    nonisolated static let maxCompareCount = 4


    /// Whether images are being compared (two or more are checked)
    var isComparing: Bool { compareSelection.count >= 2 }

    /// The images to show side by side, from left to right in the same order as the thumbnails, not the order they were checked
    var compareURLs: [URL] {
        // Each image's position is looked up once (not on every comparison of the sort)
        compareSelection.map { (url: $0, index: files.firstIndex(of: $0) ?? .max) }
            .sorted { $0.index < $1.index }
            .map(\.url)
    }

    /// Whether no more images can be checked for comparison (the limit is reached)
    var isCompareSelectionFull: Bool { compareSelection.count >= Self.maxCompareCount }

    /// Checks or unchecks an image for comparison. At the limit, no new image can be checked.
    /// - Checking another image when nothing is checked also checks the current image, and shows the two side by side
    ///   (the current image's thumbnail has no checkbox)
    /// - When unchecking leaves only one, the comparison ends and that image is shown
    func toggleCompare(_ url: URL) {
        guard !isSlideshowRunning, files.contains(url) else { return }
        if let i = compareSelection.firstIndex(of: url) {
            compareSelection.remove(at: i)
            if compareSelection.count == 1, let remaining = compareSelection.first {
                compareSelection = []
                // Switch without sliding (one of the compared images becomes the single image)
                index = files.firstIndex(of: remaining)
            }
        } else if compareSelection.isEmpty {
            // Don't check the current image itself (one image can't be compared)
            guard let current = currentURL else { return }
            guard url != current else { return }
            compareSelection = [current, url]
        } else {
            guard !isCompareSelectionFull else {
                NSSound.beep()
                return
            }
            compareSelection.append(url)
        }
        // Close the current image's Exif information when comparing starts
        if isComparing, isExifShown { exifCloseRequest += 1 }
    }

    /// Ends the comparison and unchecks all images (Esc).
    /// Returns to the image that was shown if it's still compared; otherwise shows the leftmost compared image
    func endComparison() {
        if let current = currentURL, !compareSelection.contains(current),
           let first = compareURLs.first, let i = files.firstIndex(of: first) {
            // Switch without sliding (the leftmost compared image becomes the single image)
            index = i
        }
        compareSelection = []
    }

    /// Each image's on-screen rotation (so rotated images are shown the same way in the compare view)
    func rotation(of url: URL) -> Int {
        rotations[url] ?? 0
    }
}
