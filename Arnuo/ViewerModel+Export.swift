import AppKit
import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Save As, Resize Image and Open With

/// Formats that Save As and Resize Image can write
enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg, png, heic, tiff

    var id: String { rawValue }

    var type: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        case .tiff: .tiff
        }
    }

    /// The name shown for Format in the save dialog
    var title: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .heic: "HEIC"
        case .tiff: "TIFF"
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .heic: "heic"
        case .tiff: "tiff"
        }
    }

    /// A name from the save dialog's name field with this format's extension.
    /// Only an image extension is replaced: a name the user typed without one may still contain a dot
    /// ("Trip.2024"), and dropping everything after it would cut off part of their name
    func fileName(from name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        let base = ViewerModel.supportedExtensions.contains(ext)
            ? (name as NSString).deletingPathExtension : name
        return base + "." + fileExtension
    }

    /// The format matching the original image. If it can't be written as is, JPEG for photos (RAW) and PNG otherwise
    nonisolated static func matching(_ url: URL) -> ExportFormat {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier) else { return .png }
        if type.conforms(to: .rawImage) || type.conforms(to: .jpeg) { return .jpeg }
        if type.conforms(to: .heic) || type.conforms(to: .heif) { return .heic }
        if type.conforms(to: .tiff) { return .tiff }
        return .png
    }
}

// Save As, Resize Image, Copy Image, Set as Desktop Picture and Open With
extension ViewerModel {
    /// Whether one image is shown to act on: not while comparing or editing, when it's unclear which image an
    /// action applies to (rotating and sharing)
    var showsSingleImage: Bool {
        currentURL != nil && !isComparing && !isEditing
    }

    /// Whether Save As, Resize Image, Open With, Print and Move to Trash can be used: also not during a slideshow,
    /// which moves on to another image meanwhile
    var canExport: Bool {
        showsSingleImage && !isSlideshowRunning
    }

    /// Saves the current image, choosing the name and format. If it's rotated on screen, it's saved in that orientation.
    /// The image is the one Save As was chosen for, followed to its new name if it was renamed while the panel was open
    func saveAs() {
        guard canExport, let url = currentURL else { return }
        callOffSlideshowStart()
        let quarterTurns = currentRotation
        presentSavePanel(for: url, size: nil, savedTurns: quarterTurns, listedThen: listedFiles,
                         export: { source, destination, format in
            ViewerModel.exportImage(from: source, quarterTurns: quarterTurns, maxPixel: nil,
                                    to: destination, format: format)
        })
    }

    /// Saves an image scaled down to the given size (the original file isn't changed).
    /// The image is the one the Resize Image panel was opened for (even if the shown image changed meanwhile),
    /// followed to its new name if it was renamed while the panel was open
    /// - Parameters:
    ///   - listedThen: The listed images when the panel was opened
    ///   - quarterTurns: The on-screen rotation when the panel was opened, which the chosen size includes. Not looked
    ///     up again here: opening an image from another folder meanwhile (the panel doesn't stop that) forgets rotations
    func saveResized(_ url: URL, listedThen: ListedFiles, quarterTurns: Int, width: Int, height: Int) {
        guard !isComparing, !isSlideshowRunning, !isEditing else { return }
        let openedFor = url
        // If it's gone meanwhile (e.g. deleted, its disk ejected, or another file saved under its name), say so
        // rather than doing nothing or resizing another file to the size chosen for this one
        // (the list isn't changed here: the folder may just not have been reread yet)
        guard let url = resizeTarget(of: url, listedThen: listedThen) else {
            showSaveFailedAlert(for: url)
            return
        }
        let maxPixel = max(width, height)
        // The rotation written into the file is the one the image is still shown with, only if it still has it: once
        // its rotation was forgotten (another folder opened meanwhile), saving over it shows the file as written,
        // rather than turning it back by the turns it no longer has. Under either name: renamed meanwhile, its rotation
        // stays under the name the panel was opened for until the folder is reread
        let stillShown = rotation(of: url) == quarterTurns || rotation(of: openedFor) == quarterTurns
        let shownTurns: Int? = stillShown ? quarterTurns : nil
        // Its save panel is modal too, so it's followed again once a destination is chosen
        presentSavePanel(for: url, size: (width, height), savedTurns: shownTurns, listedThen: listedFiles,
                         export: { source, destination, format in
            ViewerModel.exportImage(from: source, quarterTurns: quarterTurns, maxPixel: maxPixel,
                                    size: (width, height), to: destination, format: format)
        })
    }

    /// Where the image the Resize Image panel (or a save panel) was opened for is now: its name, or the name it was renamed to.
    /// nil if it's gone, or if its name now holds another file (saved over by another app, also when the old file was
    /// kept as a backup under another name): that isn't the image whose size was chosen (internal so tests can use it)
    /// - Parameter listedThen: The listed images when the panel was opened
    func resizeTarget(of url: URL, listedThen: ListedFiles) -> URL? {
        // Its new name if it was renamed; otherwise its name (also when it isn't listed, e.g. another folder was opened)
        let target = listedURL(of: url, listedThen: listedThen) ?? url
        guard FileManager.default.fileExists(atPath: target.path) else { return nil }
        // It must still be the same file. Its identifier is read afresh, as the folder may not have been reread yet
        guard let identifier = listedThen.identifiers[url] else { return target }
        return Self.fileIdentifier(of: target) == identifier ? target : nil
    }

    /// The size of the current image to resize from (pixels, with the EXIF orientation and the on-screen rotation applied)
    var currentExportSize: (width: Int, height: Int)? {
        guard let url = currentURL else { return nil }
        return Self.exportSize(of: url, quarterTurns: currentRotation)
    }

    /// Shows the save dialog and writes to the chosen location and format
    /// - Parameters:
    ///   - url: The original image (for the suggested name and format, and the folder to save in)
    ///   - directory: The folder to open first (url's folder if omitted). Opens Pictures if it no longer exists
    ///   - export: The writing work (runs on a background thread), given the image to read (url, or where it is now
    ///     if listedThen is given), the destination and the format
    ///   - listedThen: The listed images when the panel was opened, to follow url to its new name if it was renamed
    ///     while the panel was open (the folder is reread in the panel's modal loop). If it's gone, or its name now
    ///     holds another file, nothing is saved and an alert says so. nil: url is used as it is
    ///   - savedTurns: The on-screen rotation of url written into the file (nil if the file isn't url's image as shown,
    ///     e.g. an edited copy)
    ///   - started: Called when the destination is chosen and writing starts
    ///   - completion: Called when writing finishes (whether it was saved)
    func presentSavePanel(for url: URL, directory: URL? = nil, size: (width: Int, height: Int)?, suffix: String? = nil,
                                  preferredFormat: ExportFormat? = nil, savedTurns: Int? = nil,
                                  listedThen: ListedFiles? = nil,
                                  started: (() -> Void)? = nil,
                                  export: @escaping @Sendable (_ source: URL, _ destination: URL, ExportFormat) -> Bool,
                                  completion: ((Bool) -> Void)? = nil) {
        let panel = NSSavePanel()
        let accessory = SaveFormatAccessory(panel: panel, format: preferredFormat ?? ExportFormat.matching(url))
        panel.accessoryView = accessory.view
        let folder = directory ?? url.deletingLastPathComponent()
        panel.directoryURL = FileManager.default.fileExists(atPath: folder.path)
            ? folder : FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = Self.exportFileName(for: url, format: accessory.format, size: size, suffix: suffix)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        var source = url
        if let listedThen {
            guard let target = resizeTarget(of: url, listedThen: listedThen) else {
                showSaveFailedAlert(for: url)
                return
            }
            source = target
        }
        started?()
        write(to: destination, format: accessory.format, from: source, savedTurns: savedTurns,
              export: { [source] destination, format in export(source, destination, format) }, completion: completion)
    }

    /// Writes the file chosen in the save panel in the background. Counted in savesInProgress while it's written,
    /// so quitting meanwhile waits for it (internal so tests can use it without a panel)
    /// - Parameters:
    ///   - failureAlert: Shows that saving failed (nil: the alert). Tests set it to see it without a dialog
    func write(to destination: URL, format: ExportFormat, from url: URL, savedTurns: Int?,
               export: @escaping @Sendable (URL, ExportFormat) -> Bool,
               completion: ((Bool) -> Void)?, failureAlert: ((URL) -> Void)? = nil) {
        savesInProgress += 1
        Task {
            let saved = await Task.detached(priority: .userInitiated) { export(destination, format) }.value
            savesInProgress -= 1
            if saved { didSave(to: destination, from: url, savedTurns: savedTurns) }
            completion?(saved)
            // Quitting was asked while writing (the edited copy's completion may have answered already)
            answerPostponedQuit(saved: saved)
            if !saved { (failureAlert ?? showSaveFailedAlert)(destination) }
        }
    }

    /// After saving over a listed image (e.g. Save As with the same name), the saved file already has the on-screen rotation,
    /// so its on-screen rotation is reset (otherwise it would be shown rotated twice).
    /// When the image saved over itself and was rotated further while the file was written, only the turns written
    /// into the file are taken off, so those later turns stay
    /// - Parameters:
    ///   - source: The image that was saved
    ///   - savedTurns: Its on-screen rotation written into the file (nil: reset the rotation)
    func didSave(to destination: URL, from source: URL? = nil, savedTurns: Int? = nil) {
        let saved = destination.resolvingSymlinksInPath()
        let path = saved.path
        // On a case-insensitive volume, saving as Photo.JPG replaces the listed photo.jpg, so compare the files themselves
        let savedID = (try? saved.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
        // Rotated images, and listed ones by the saved name: an unrotated image saved over also needs its new
        // identifier at once, or Save As or Resize Image chosen before the folder is reread would take the saved file
        // for one saved over by another app and refuse it. (A listed symbolic link under another name is updated
        // at the reread)
        let name = saved.lastPathComponent
        let listedByName = files.filter { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }
        for url in Set(rotations.keys).union(listedByName) {
            let listed = url.resolvingSymlinksInPath()
            let isSaved: Bool
            if listed.path == path {
                isSaved = true
            } else if listed.path.lowercased() == path.lowercased(), let savedID,
                      let id = (try? listed.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier,
                      id.isEqual(savedID) {
                isSaved = true
            } else {
                isSaved = false
            }
            guard isSaved else { continue }
            // The saved file's date and identifier, read now rather than at the next folder reread: with the rotation
            // changed but the old ones kept, the image shown would count as the same and be shown turned back for a
            // moment (or until a reread, if none comes). With the new ones, the saved file loads and takes the rotation
            // (only for listed images: rotations can still hold images of a folder opened before).
            // Read as the folder listing records them: for a symbolic link, the link's identifier combined with its
            // target's, and the date of the file it points to (otherwise the next reread would see another date and
            // load the image again)
            if files.contains(url) {
                let stamp = Self.fileStamp(of: url)
                if let identifier = stamp.identifier { fileIdentifiers[url] = identifier }
                // (fileStamp gives distantPast when the date can't be read)
                if stamp.date != .distantPast {
                    // Just written by Arnuo: it's readable
                    validatedFiles[url] = FileStamp(date: stamp.date, identifier: fileIdentifiers[url])
                    modificationDates[url] = stamp.date
                }
            }
            // Saved over itself: keep turns made while the file was being written. Another image saved over this one
            // holds that image now, so this one's rotation no longer applies
            if url == source, let savedTurns {
                let left = normalizedTurns((rotations[url] ?? 0) - savedTurns)
                rotations[url] = left == 0 ? nil : left
            } else {
                rotations[url] = nil
            }
        }
    }

    private func showSaveFailedAlert(for url: URL) {
        showWarning(String(localized: "The image couldn’t be saved."),
                    informativeText: url.lastPathComponent, asSheet: false)
    }

    /// The name suggested in the save dialog. For Resize Image, the size is appended (e.g. photo-1280x853.jpg)
    nonisolated static func exportFileName(for url: URL, format: ExportFormat,
                                           size: (width: Int, height: Int)?, suffix: String? = nil) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        if let size { name += "-\(size.width)x\(size.height)" }
        if let suffix { name += suffix }
        return name + "." + format.fileExtension
    }

    /// The image's size (pixels, with the EXIF orientation and the on-screen rotation applied)
    nonisolated static func exportSize(of url: URL, quarterTurns: Int) -> (width: Int, height: Int)? {
        guard let size = ImageSize.pixelSize(of: url) else { return nil }
        return quarterTurns % 2 == 0 ? size : (size.height, size.width)
    }

    /// The height for a given width (keeping the aspect ratio, at least 1 pixel)
    nonisolated static func resizedHeight(forWidth width: Int, original: (width: Int, height: Int)) -> Int {
        scaledSide(original.height, as: original.width, becomes: width)
    }

    /// The width for a given height (keeping the aspect ratio, at least 1 pixel)
    nonisolated static func resizedWidth(forHeight height: Int, original: (width: Int, height: Int)) -> Int {
        scaledSide(original.width, as: original.height, becomes: height)
    }

    /// One side scaled by the factor that turns the other side from `side` into `newSide` (rounded, at least 1)
    private nonisolated static func scaledSide(_ other: Int, as side: Int, becomes newSide: Int) -> Int {
        guard side > 0 else { return 1 }
        return max(1, Int((Double(newSide) * Double(other) / Double(side)).rounded()))
    }

    /// Writes an image. Applies the EXIF orientation and the on-screen rotation to the image itself, and scales the long side down to maxPixel if given.
    /// Exif, GPS and other information is kept. Overwriting the original is safe too, since the file is replaced only after it's fully written
    /// - Parameter size: The exact size to save at (Resize Image: the size its panel showed, after the rotation).
    ///   ImageIO's scaled-down loading rounds the short side down, and the panel rounds it to the nearest pixel,
    ///   so without it the saved image could be a pixel shorter than the size shown and put in the file name.
    ///   Only such a rounding difference (a pixel at most on each side) is made up: an image that differs more
    ///   (turned another way, or decoded smaller than its file says) is saved as decoded, not squashed or enlarged
    nonisolated static func exportImage(from url: URL, quarterTurns: Int, maxPixel: Int?,
                                        size: (width: Int, height: Int)? = nil,
                                        to destinationURL: URL, format: ExportFormat) -> Bool {
        guard var image = decodedImage(at: url, quarterTurns: quarterTurns, maxPixel: maxPixel) else { return false }
        if let size, size.width > 0, size.height > 0, image.width != size.width || image.height != size.height,
           abs(image.width - size.width) <= 1, abs(image.height - size.height) <= 1 {
            // Scale once, from a larger copy, rather than stretching the scaled-down image by a pixel
            // (a second resampling would make it softer)
            let larger = decodedImage(at: url, quarterTurns: quarterTurns, maxPixel: maxPixel.map { $0 * 2 }) ?? image
            guard let exact = resized(larger, width: size.width, height: size.height, keepingFormat: true) else { return false }
            image = exact
        }
        return writeImage(image, metadataFrom: url, to: destinationURL, format: format)
    }

    /// Writes an image to a file, keeping the original image's Exif and other information.
    /// It's written to a hidden file in the same folder first and then swapped in, so even an overwrite can't be left half-written
    nonisolated static func writeImage(_ image: CGImage, metadataFrom url: URL,
                                       to destinationURL: URL, format: ExportFormat) -> Bool {
        // JPEG can't store transparency, so make transparent areas white (they'd be black otherwise)
        var image = image
        if format == .jpeg {
            // If it can't be flattened, don't save (the transparent areas would turn black)
            guard let flattened = flattenedOnWhite(image) else { return false }
            image = flattened
        }
        let folder = destinationURL.deletingLastPathComponent()
        // Write to a hidden file in the same folder, then swap it in (it doesn't appear in the list)
        let temporaryURL = folder.appendingPathComponent(".arnuo-\(UUID().uuidString).\(format.fileExtension)")
        guard let destination = CGImageDestinationCreateWithURL(
            temporaryURL as CFURL, format.type.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, exportProperties(of: url, format: format) as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: temporaryURL)
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: temporaryURL)
            } else {
                try FileManager.default.moveItem(at: temporaryURL, to: destinationURL)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            return false
        }
    }

    /// The information for the written image: the original's Exif, GPS and IPTC, with the orientation set to normal
    /// (the orientation is already applied to the image itself)
    nonisolated private static func exportProperties(of url: URL, format: ExportFormat) -> [CFString: Any] {
        var properties: [CFString: Any] = [:]
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any] {
            if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                // The size may change, so don't keep the old values
                exif[kCGImagePropertyExifPixelXDimension] = nil
                exif[kCGImagePropertyExifPixelYDimension] = nil
                properties[kCGImagePropertyExifDictionary] = exif
            }
            for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
                if let value = props[key] { properties[key] = value }
            }
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                properties[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        properties[kCGImagePropertyOrientation] = 1
        if format == .jpeg || format == .heic {
            properties[kCGImageDestinationLossyCompressionQuality] = 0.9
        }
        return properties
    }

    /// An image with transparency, composited over white. The image as it is if it has no transparency,
    /// and nil if compositing failed
    nonisolated static func flattenedOnWhite(_ image: CGImage) -> CGImage? {
        image.hasAlpha ? image.flattened(onGray: 1) : image
    }

    /// Scales down so the long side is maxPixel
    nonisolated static func scaled(_ image: CGImage, maxPixel: Int) -> CGImage? {
        guard maxPixel > 0, max(image.width, image.height) > maxPixel else { return image }
        let fitted = fittedSize(width: Double(image.width), height: Double(image.height), maxPixel: Double(maxPixel))
        return resized(image, width: fitted.width, height: fitted.height)
    }

    /// The size with its long side at most maxPixel, keeping the aspect ratio (each side rounded, and at least 1).
    /// The one rule for scaling down, so images, thumbnails and drawn SVGs come out at the same size
    nonisolated static func fittedSize(width: Double, height: Double, maxPixel: Double) -> (width: Int, height: Int) {
        let longest = max(width, height)
        let ratio = longest > maxPixel ? maxPixel / longest : 1
        return (max(1, Int((width * ratio).rounded())), max(1, Int((height * ratio).rounded())))
    }

    /// Draws the image at the given size, as RGBA (in sRGB unless the image is RGB), which the editor, thumbnails
    /// and Copy Image are built for.
    /// - Parameter keepingFormat: Keep an opaque image without an alpha channel and a grayscale one gray instead,
    ///   so making up Resize Image's rounding pixel doesn't change the saved file's format
    nonisolated static func resized(_ image: CGImage, width: Int, height: Int, keepingFormat: Bool = false) -> CGImage? {
        var grayContext: CGContext?
        if keepingFormat, !image.hasAlpha, image.colorSpace?.model == .monochrome {
            let bits = image.bitsPerComponent > 8 ? 16 : 8
            grayContext = CGContext(data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0,
                                    space: image.colorSpace ?? CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue)
                ?? CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }
        guard let context = grayContext ?? image.makeBitmapContext(
            width: width, height: height, alpha: !keepingFormat || image.hasAlpha ? .premultipliedLast : .noneSkipLast) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: Copy Image

    /// Copies the current image to the clipboard (⌘C). If it's rotated on screen, the image is in that orientation.
    /// Works with apps that paste images (PNG, TIFF) and apps that paste files (such as Finder)
    func copyCurrentImage() {
        guard canExport, let url = currentURL else { return }
        let quarterTurns = currentRotation
        // A large image takes a while to convert, so an earlier copy can finish after a later one: keep only the latest
        copyGeneration += 1
        let generation = copyGeneration
        Task { [weak self] in
            let data = await Task.detached(priority: .userInitiated) {
                ViewerModel.pasteboardData(for: url, quarterTurns: quarterTurns)
            }.value
            guard let self, generation == self.copyGeneration else { return }
            guard let data else {
                NSSound.beep()
                return
            }
            let item = NSPasteboardItem()
            item.setData(data.png, forType: .png)
            item.setData(data.tiff, forType: .tiff)
            // If it isn't rotated, it can also be pasted as the original file
            if quarterTurns == 0 { item.setString(url.absoluteString, forType: .fileURL) }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
        }
    }

    /// The image data to put on the clipboard (PNG and TIFF)
    nonisolated static func pasteboardData(for url: URL, quarterTurns: Int) -> (png: Data, tiff: Data)? {
        guard let image = decodedImage(at: url, quarterTurns: quarterTurns, maxPixel: 8192),
              let png = encode(image, type: .png),
              let tiff = encode(image, type: .tiff) else { return nil }
        return (png, tiff)
    }

    /// Loads an image as a CGImage with the on-screen rotation applied (and the EXIF orientation).
    /// If maxPixel is given, scales the long side down to it. Used for saving, copying, text recognition and sharing copies
    nonisolated static func decodedImage(at url: URL, quarterTurns: Int, maxPixel: Int?) -> CGImage? {
        // At full size, keep more than 8 bits per channel (16-bit PNG and TIFF) when the file has them
        if maxPixel == nil, let deep = deepColorImage(at: url) {
            return rotate(deep, quarterTurns: quarterTurns)
        }
        guard let decoded = CanvasView.decodeImage(at: url, maxPixel: maxPixel) else { return nil }
        // Formats read with NSImage (SVG, ICO, ICNS) aren't scaled down when loaded: processingImage(maxPixel:) does it
        let image = if let maxPixel { decoded.processingImage(maxPixel: maxPixel) } else { decoded.processingImage }
        guard let image else { return nil }
        return rotate(image, quarterTurns: quarterTurns)
    }

    /// The full-size image with more than 8 bits per channel and the EXIF orientation applied.
    /// nil for images with 8 bits or fewer, RAW and formats read with NSImage (they're read the usual way).
    /// The usual loading (ImageIO's thumbnail functions) gives 8 bits per channel, which would cause banding when saving
    nonisolated static func deepColorImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              !ImageFormat.isReadWithNSImage(url, source: source),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              !type.conforms(to: .rawImage),
              // The image shown (an icon named .svg is read with ImageIO, at its largest image)
              case let index = Thumbnailer.largestImageIndex(of: source),
              let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let depth = props[kCGImagePropertyDepth] as? Int, depth > 8,
              let image = CGImageSourceCreateImageAtIndex(source, index, nil), image.hasDeepColor else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        guard (2...8).contains(orientation) else { return image }
        let oriented = CIImage(cgImage: image).oriented(forExifOrientation: Int32(orientation))
        return EditRenderer.context.createCGImage(oriented, from: oriented.extent, format: .RGBA16,
                                                  colorSpace: image.drawingColorSpace)
    }

    /// Encodes an image as file data
    nonisolated static func encode(_ image: CGImage, type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    // MARK: Set as Desktop Picture

    /// Sets the current image as the desktop picture on all displays. If it's rotated on screen, the image is in that orientation
    func setCurrentImageAsDesktopPicture() {
        guard canExport, let url = currentURL else { return }
        let quarterTurns = currentRotation
        // An earlier request can finish converting after a later one: set only the latest
        desktopPictureGeneration += 1
        let generation = desktopPictureGeneration
        Task { [weak self] in
            let file = await Task.detached(priority: .userInitiated) {
                ViewerModel.desktopPictureFile(for: url, quarterTurns: quarterTurns,
                                               folder: ViewerModel.desktopPictureFolder)
            }.value
            guard let self, generation == self.desktopPictureGeneration else { return }
            guard let file else {
                self.showDesktopPictureFailedAlert()
                return
            }
            do {
                for screen in NSScreen.screens {
                    // Keep each display's own scaling and fill color (empty options would reset them)
                    let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
                    try NSWorkspace.shared.setDesktopImageURL(file, for: screen, options: options)
                }
            } catch {
                self.showDesktopPictureFailedAlert()
            }
        }
    }

    /// Where rotated or converted desktop pictures are kept (~/Library/Application Support/Arnuo/Desktop Pictures)
    nonisolated static var desktopPictureFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Arnuo", isDirectory: true)
            .appendingPathComponent("Desktop Pictures", isDirectory: true)
    }

    /// The file to use as the desktop picture. Always makes a copy in folder and uses it
    /// (using the original would make the desktop picture disappear if the photo were later moved or deleted).
    /// If macOS can use the format as is and it isn't rotated, the file is copied as is;
    /// otherwise it's made into a HEIC with the orientation applied. Older ones are kept, up to keepCount, newest first
    /// (another desktop (Space) may still be using them)
    nonisolated static func desktopPictureFile(for url: URL, quarterTurns: Int, folder: URL,
                                               keepCount: Int = desktopPictureKeepCount) -> URL? {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let usable: [UTType] = [.jpeg, .png, .heic, .heif, .tiff]
        let copiesAsIs = quarterTurns == 0
            && UTType(filenameExtension: url.pathExtension).map { type in usable.contains { type.conforms(to: $0) } } == true
        // Use a new name each time (with the same name, macOS may keep using the previous picture)
        let fileExtension = copiesAsIs ? url.pathExtension.lowercased() : "heic"
        let name = Self.desktopPictureName(base: url.deletingPathExtension().lastPathComponent,
                                           tag: String(UUID().uuidString.prefix(8)), fileExtension: fileExtension)
        let destination = folder.appendingPathComponent(name)
        if copiesAsIs {
            do {
                // For a symbolic link, copy the image it points to (a copied link may point to nothing from the new folder)
                try fileManager.copyItem(at: url.resolvingSymlinksInPath(), to: destination)
            } catch {
                return nil
            }
        } else {
            guard exportImage(from: url, quarterTurns: quarterTurns, maxPixel: nil, to: destination, format: .heic)
            else { return nil }
        }
        // The copy keeps the original file's dates, so set them to now (to tell old ones apart)
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
        removeOldDesktopPictures(in: folder, keeping: destination, keepCount: keepCount)
        return destination
    }

    /// How many desktop picture copies to keep, newest first
    nonisolated static let desktopPictureKeepCount = 5

    /// Keeps only keepCount desktop picture copies, newest first, and removes the rest (the one just made is always kept)
    nonisolated static func removeOldDesktopPictures(in folder: URL, keeping current: URL, keepCount: Int) {
        let fileManager = FileManager.default
        let files = (try? fileManager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles)) ?? []
        func date(_ file: URL) -> Date {
            (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        let older = files.filter { $0.lastPathComponent != current.lastPathComponent }
            .sorted { date($0) > date($1) }
        for file in older.dropFirst(max(keepCount - 1, 0)) {
            try? fileManager.removeItem(at: file)
        }
    }

    private func showDesktopPictureFailedAlert() {
        showWarning(String(localized: "The desktop picture couldn’t be set."), asSheet: false)
    }

    // MARK: Open With

    /// The apps that can open the current image, with the default app first and Arnuo itself excluded.
    /// Kept only briefly, so installing apps or changing the default app is reflected
    /// - Parameter now: The current time (so tests can advance it)
    func applicationsForCurrentImage(now: Date = Date()) -> [URL] {
        guard let url = currentURL else { return [] }
        let key = url.pathExtension.lowercased()
        if let cached = openWithApplicationsCache[key],
           now.timeIntervalSince(cached.date) < Self.openWithCacheLifetime {
            return cached.apps
        }
        let workspace = NSWorkspace.shared
        let ownID = Bundle.main.bundleIdentifier
        var seen: Set<String> = []
        var apps: [URL] = []
        let candidates = [workspace.urlForApplication(toOpen: url)].compactMap { $0 }
            + workspace.urlsForApplications(toOpen: url)
        for app in candidates {
            // If the same app is also in another location, keep only one
            let id = Bundle(url: app)?.bundleIdentifier ?? app.path
            guard id != ownID, seen.insert(id).inserted else { continue }
            apps.append(app)
        }
        openWithApplicationsCache[key] = (apps, now)
        // Looked up again with the list, so a renamed app or a new icon shows within the same few seconds
        openWithLabels = [:]
        return apps
    }

    /// The name and icon an app is shown with in Open With
    func openWithLabel(_ appURL: URL) -> (name: String, icon: NSImage) {
        if let label = openWithLabels[appURL] { return label }
        let label = (Self.applicationName(appURL), Self.applicationIcon(appURL))
        openWithLabels[appURL] = label
        return label
    }

    /// How long to remember the Open With apps (seconds)
    nonisolated static let openWithCacheLifetime: TimeInterval = 5

    /// Opens the current image in the given app (opens the original file; the on-screen rotation isn't applied)
    func openCurrentImage(withApplication appURL: URL) {
        guard canExport, let url = currentURL else { return }
        open(url, withApplication: appURL)
    }

    /// Opens the given image in the given app
    private func open(_ url: URL, withApplication appURL: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: appURL,
                                configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    /// Finder's location (shown in Open With; looked up once, as Finder doesn't move)
    nonisolated static let finderURL: URL? =
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")

    /// Shows the current image's file selected in Finder
    func revealCurrentImageInFinder() {
        guard canExport, let url = currentURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Opens the current image in an app chosen from outside the list
    func openCurrentImageWithOtherApplication() {
        // The image it was chosen for: the folder can be reread while the panel is open (main-queue work still runs
        // in its modal loop), so currentURL may then name another image
        guard canExport, let url = currentURL else { return }
        callOffSlideshowStart()
        let listedThen = listedFiles
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let appURL = panel.url else { return }
        // Follow a rename made meanwhile; if the image is gone (or its name holds a new file), don't open anything
        guard let target = listedURL(of: url, listedThen: listedThen) else { NSSound.beep(); return }
        open(target, withApplication: appURL)
    }

    /// The desktop picture copy's name: the image's name, a tag and the extension. The image's name is shortened
    /// so the whole name stays within 255 bytes (the file name limit), or a long name couldn't be copied
    /// (internal so tests can use it)
    nonisolated static func desktopPictureName(base: String, tag: String, fileExtension: String) -> String {
        let suffix = "-" + tag + "." + fileExtension
        // Counted decomposed, the longest way a file system may store it
        func bytes(_ text: String) -> Int { text.decomposedStringWithCanonicalMapping.utf8.count }
        var base = base
        while !base.isEmpty, bytes(base) + bytes(suffix) > 255 {
            base.removeLast()
        }
        return base + suffix
    }

    /// The app name shown in the menu (without ".app")
    nonisolated static func applicationName(_ appURL: URL) -> String {
        let name = FileManager.default.displayName(atPath: appURL.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// The app icon shown in the menu (16 points)
    static func applicationIcon(_ appURL: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}

/// The Format chooser shown at the bottom of the save dialog. Choosing another format updates the type and the name's extension
@MainActor
private final class SaveFormatAccessory: NSObject {
    private weak var panel: NSSavePanel?
    private(set) var format: ExportFormat
    let view: NSView
    private let popup: NSPopUpButton

    init(panel: NSSavePanel, format: ExportFormat) {
        self.panel = panel
        self.format = format
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        self.popup = popup
        let label = NSTextField(labelWithString: String(localized: "Format:"))
        for item in ExportFormat.allCases { popup.addItem(withTitle: item.title) }
        popup.selectItem(at: ExportFormat.allCases.firstIndex(of: format) ?? 0)
        label.sizeToFit()
        popup.sizeToFit()
        let spacing: CGFloat = 8
        let margin: CGFloat = 20
        let height = max(label.frame.height, popup.frame.height) + 24
        let width = margin * 2 + label.frame.width + spacing + max(popup.frame.width, 100)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        label.frame.origin = NSPoint(x: margin, y: (height - label.frame.height) / 2)
        popup.frame = NSRect(x: margin + label.frame.width + spacing, y: (height - popup.frame.height) / 2,
                             width: max(popup.frame.width, 100), height: popup.frame.height)
        container.addSubview(label)
        container.addSubview(popup)
        view = container
        super.init()
        popup.target = self
        popup.action = #selector(formatChanged(_:))
        panel.allowedContentTypes = [format.type]
    }

    @objc private func formatChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard ExportFormat.allCases.indices.contains(index), let panel else { return }
        format = ExportFormat.allCases[index]
        panel.allowedContentTypes = [format.type]
        panel.nameFieldStringValue = format.fileName(from: panel.nameFieldStringValue)
    }
}
