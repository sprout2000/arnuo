import AppKit

/// Greys out files in the Open dialog that one of its types brings with it but that aren't opened (e.g. .svgz under
/// SVG), so they can't be chosen only to be refused as unsupported
final class OpenPanelFilter: NSObject, NSOpenSavePanelDelegate {
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        Self.enables(url)
    }

    /// Whether the dialog lets the file (or folder, to go into it) be chosen. Separate so tests can check it
    nonisolated static func enables(_ url: URL) -> Bool {
        url.hasDirectoryPath || !ViewerModel.excludedExtensions.contains(url.pathExtension.lowercased())
    }
}
