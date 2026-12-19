import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A folder listing: the supported images by name, with their modification dates and file identifiers
struct FolderListing: Sendable {
    let files: [URL]
    let dates: [URL: Date]
    /// File identifiers (numbers that don't change on rename), used to recognize renamed files as the same images
    var identifiers: [URL: UInt64] = [:]
}

/// Which file a content check was for: its modification date and file identifier at the time.
/// A check counts only while both still match the listed file, so a file that takes a checked one's name
/// (even with the same date, e.g. a copy that kept its date) or comes back after it was deleted is checked again
struct FileStamp: Equatable, Sendable {
    var date: Date
    var identifier: UInt64?
}

/// The model holding the screen state. Used only from the UI (SwiftUI and AppKit), so it's on the main actor
@MainActor
final class ViewerModel: ObservableObject {
    static let shared = ViewerModel()

    nonisolated static let supportedExtensions: Set<String> = Set([
        "gif", "jpg", "jpeg", "jxl", "png", "svg", "ico", "icns", "webp", "heic", "heif", "avif", "tif", "tiff", "bmp",
        // JPEG 2000, Photoshop and TGA
        "jp2", "j2k", "jpf", "jpx", "psd", "tga"
    ]).union(alternateExtensions).union(rawExtensions)

    /// Other extensions of supported formats. The content is JPEG (jfif, jpe), APNG (apng),
    /// HEIC and AVIF image sequences (heics, avifs), HEIF (hif, written by Fujifilm cameras), BMP (dib),
    /// or JPEG 2000 (j2k, jpf, jpx, j2c), which the current loading and playback
    /// handle as they are. They're also listed by extension in Info.plist and the Open dialog, in case macOS doesn't
    /// map them to the formats' types. macOS's types for HEIF, BMP and JPEG 2000 include hif, dib and j2c, so leaving
    /// them out would offer those files in Finder and the Open dialog and then refuse them
    nonisolated static let alternateExtensions: Set<String> = ["jfif", "jpe", "apng", "heics", "avifs", "hif", "dib",
                                                               "j2k", "jpf", "jpx", "j2c"]

    /// Extensions that a type of the Open dialog brings with it but that aren't opened: compressed SVG (svgz), which
    /// neither NSImage nor ImageIO reads, and Olympus's ori (the type of orf also covers it), which isn't among the RAW
    /// formats Arnuo supports. The Open dialog greys them out (`OpenPanelFilter`)
    nonisolated static let excludedExtensions: Set<String> = ["svgz", "ori"]

    /// Camera RAW extensions from major camera makers, readable with macOS's built-in RAW processing
    nonisolated static let rawExtensions: Set<String> = [
        "dng",                  // Adobe (many smartphones and cameras)
        "cr2", "cr3", "crw",    // Canon
        "nef", "nrw",           // Nikon
        "arw", "srf", "sr2",    // Sony
        "raf",                  // Fujifilm
        "orf",                  // OM System and Olympus
        "rw2", "rwl",           // Panasonic and Leica
        "pef",                  // Pentax
        "srw",                  // Samsung
        "3fr", "fff",           // Hasselblad
        "iiq"                   // Phase One
    ]

    /// AVIF is readable from macOS 13 and JPEG XL from macOS 14, but UTType has no constants for them, so they're made from identifiers
    /// RAW is by extension, not the whole RAW type: macOS has RAW types for formats Arnuo doesn't open (e.g. .mrw, .x3f)
    nonisolated static let supportedTypes: [UTType] = [.gif, .jpeg, .png, .svg, .ico, .icns, .webP, .heic, .heif, .tiff, .bmp]
        + ["public.avif", "public.jpeg-xl", "public.jpeg-2000", "com.adobe.photoshop-image", "com.truevision.tga-image",
           "public.heics", "public.avis"]
            .compactMap { UTType($0) }
        // For the other extensions, macOS's type may match none of the above, so also make types from the extensions
        + alternateExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        + rawExtensions.sorted().compactMap { UTType(filenameExtension: $0) }

    /// The listed images (by name). Only ViewerModel and its extensions write them (folder handling is in ViewerModel+Folder.swift)
    @Published var files: [URL] = [] {
        didSet {
            prepareShareFile()
            // Images removed from the list are also removed from the comparison (it ends if only one is left)
            if compareSelection.contains(where: { !files.contains($0) }) {
                compareSelection.removeAll { !files.contains($0) }
                if compareSelection.count < 2 { compareSelection = [] }
            }
        }
    }
    /// Each image's modification date, used to notice overwrites with the same name and remake thumbnails
    @Published var modificationDates: [URL: Date] = [:] {
        // The file for sharing is made for each modification date, so make it again when the image is overwritten
        didSet { prepareShareFile() }
    }
    @Published var index: Int? {
        // When the image to show changes, check its file still exists (after the change has been handled)
        didSet {
            DispatchQueue.main.async { [weak self] in self?.checkCurrentFile() }
            prepareShareFile()
            // With no image left (closed, trashed, deleted or ejected), an open Exif popover would stay up empty
            // over the disabled button (and keep the full-screen toolbar shown)
            if index == nil { closeExif() }
        }
    }
    /// Whether to show the thumbnail strip (a row at the bottom of the window)
    @Published var showThumbnails = false
    /// Whether the Settings panel (sheet) is shown
    @Published var showSettings = false
    /// Whether the Resize Image panel (sheet) is shown
    @Published var showResize = false {
        didSet { if showResize { callOffSlideshowStart() } }
    }
    /// The image shown in the Recognize Text panel (nil if not shown)
    @Published var textRecognitionTarget: TextRecognitionTarget?

    /// Whether a sheet is shown on the image window (Settings, Resize Image, Recognized Text or an alert).
    /// Commands for the image are ignored meanwhile, as keys are (menu shortcuts would otherwise reach the image behind it)
    var isSheetShown: Bool {
        showSettings || showResize || textRecognitionTarget != nil || viewerWindow?.attachedSheet != nil
    }
    /// The image being edited and its edits (nil if not editing)
    @Published var editSession: EditSession? {
        // A session that ended stops copying its original aside in the background, so that copy doesn't keep
        // the original's disk in use (and can't be ejected) after editing is over
        didSet { if oldValue !== editSession { oldValue?.original.stopPreparing() } }
    }
    /// The apps listed in Open With (per extension; remembered briefly so they aren't looked up every time the menu is drawn)
    var openWithApplicationsCache: [String: (apps: [URL], date: Date)] = [:]
    /// The names and icons shown in Open With (the menu is redrawn on every change to the model, such as each image
    /// moved to; looking them up each time would read the disk for every app). Renewed with the app list
    var openWithLabels: [URL: (name: String, icon: NSImage)] = [:]
    /// Each image's on-screen rotation (in 90° steps). The files themselves aren't changed
    @Published var rotations: [URL: Int] = [:] {
        didSet { prepareShareFile() }
    }
    /// Whether a slideshow is running
    @Published private(set) var isSlideshowRunning = false
    /// The slideshow's timer (internal so tests can read when it fires next)
    private(set) var slideshowTimer: Timer?
    /// Seconds until the slideshow moves to the next image (changeable in Settings)
    nonisolated static let slideshowIntervalKey = "ArnuoSlideshowInterval"
    /// The defaults key of the older setting "Slide when switching images".
    /// Now chosen with TransitionStyle (None, Slide, Crossfade). If it was on in the older version, it carries over as Slide
    nonisolated static let slideTransitionKey = "ArnuoSlideTransition"
    nonisolated static let defaultSlideshowInterval: TimeInterval = 3
    nonisolated static let slideshowIntervalRange: ClosedRange<TimeInterval> = 1...30
    /// (internal so tests can read it)
    var slideshowInterval: TimeInterval {
        Self.clampedSlideshowInterval(
            UserDefaults.standard.object(forKey: Self.slideshowIntervalKey) as? Double
        )
    }

    /// A stored interval brought into slideshowIntervalRange.
    /// The value comes from defaults, which anyone can write (`defaults write`, a damaged plist),
    /// so NaN and infinities fall back to the default: min/max would let NaN through to the timer,
    /// and converting it or a huge value to Int would trap
    nonisolated static func clampedSlideshowInterval(_ value: Double?) -> TimeInterval {
        guard let value, value.isFinite else { return defaultSlideshowInterval }
        return min(max(value, slideshowIntervalRange.lowerBound), slideshowIntervalRange.upperBound)
    }

    /// The main window showing the image (so key handling applies only to this window)
    weak var viewerWindow: NSWindow? {
        didSet { if viewerWindow !== oldValue { observeSheets(of: viewerWindow) } }
    }
    /// Observers of sheets (alerts) starting and ending on the image window
    private var sheetObservers: [NSObjectProtocol] = []

    /// When a sheet starts or ends on the image window, tells the views to update.
    /// isSheetShown reads the window's attached sheet, which isn't published, so menu items disabled while an alert
    /// was shown would otherwise stay disabled after it closes, until something else changed
    private func observeSheets(of window: NSWindow?) {
        sheetObservers.forEach { NotificationCenter.default.removeObserver($0) }
        sheetObservers = []
        guard let window else { return }
        sheetObservers = [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // A sheet opened while the slideshow waits for the zoom to return (Save As, Resize Image, Move to
                    // Trash, Recognize Text) calls off the start, so the slideshow doesn't begin behind it
                    if name == NSWindow.willBeginSheetNotification { self?.isSlideshowStarting = false }
                }
                // After the sheet has been attached or removed, so isSheetShown reads the new state
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.objectWillChange.send() }
                }
            }
        }
    }

    /// The zoom state. It changes about 60 times a second while zooming, so it's an object separate from ViewerModel,
    /// and only the views that show the scale (the zoom level field, the slider, the full screen pop-up) are updated
    let zoom = ZoomState()

    /// The canvas currently shown (for zooming)
    weak var canvas: CanvasView?
    /// Watches the open image's folder for changes (to remove files that disappear from the list)
    var folderWatcher: DispatchSourceFileSystemObject? {
        didSet { folderWatchGeneration &+= 1 }
    }
    /// Changes each time the folder watcher is replaced or stopped, so a background lookup made for the earlier
    /// watcher isn't used (the folder may have been made again or reopened under the same path)
    var folderWatchGeneration = 0
    /// Whether the next folder reread is the one that follows a reread starting the watcher again. That one doesn't
    /// start it again, so a folder whose watcher never matches isn't reread forever
    var rereadFollowsRewatch = false
    var watchedFolder: URL?
    /// The watched folder's file descriptor. It keeps pointing to the same folder after a rename or move,
    /// so the new location can be found from it
    var watchedFolderFD: Int32?
    var refreshWork: DispatchWorkItem?
    /// Whether the moved folder's new location is being listed (before switching to it)
    var isRelocatingFolder = false
    /// The folder reread number. After a new reread or reopening an image, earlier results aren't used
    var refreshGeneration = 0
    /// Whether the opened image's folder is being listed in the background (then the watcher's rereads wait for it)
    var isListingOpenedFolder = false
    /// Whether the folder changed while it was being listed (it's reread once the listing is done)
    var refreshSkippedWhileListing = false
    /// Files whose content was checked and found readable, with the date and identifier of the file that was read
    var validatedFiles: [URL: FileStamp] = [:]
    /// Files removed from the list (e.g. unreadable or couldn't be moved to the Trash), with their modification dates at the time.
    /// They aren't added back when the folder is reread (they are again if overwritten with a new modification date,
    /// or if another file replaces them with the same date, which `fileIdentifiers` tells)
    var rejectedFiles: [URL: Date] = [:]
    /// The listed images' file identifiers, used to recognize renamed files when the folder is reread
    var fileIdentifiers: [URL: UInt64] = [:]

    /// The names of symbolic links in the folder that images were opened through (listed, unlike other links)
    var listedLinkNames: Set<String> = []

    /// Whether the folder is the one being watched (the folder of the listed images)
    func isWatchedFolder(_ folder: URL) -> Bool {
        watchedFolder?.standardizedFileURL.path == folder.standardizedFileURL.path
    }

    /// Whether the file is a symbolic link (not following it)
    nonisolated static func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    /// A number to stop background checks that became stale, e.g. after reopening the folder
    var validationGeneration = 0
    /// The Copy Image request number. Only the latest request's image goes on the clipboard
    var copyGeneration = 0
    /// The Set as Desktop Picture request number. Only the latest request's image is set
    var desktopPictureGeneration = 0
    var keyMonitor: Any?
    /// Whether the key being handled is a key repeat from holding it down (then switching isn't animated)
    var isNavigationKeyRepeat = false

    /// The images checked for comparison (thumbnail checkboxes), in the order checked (the display order is compareURLs).
    /// The current image is added automatically when another image is checked, so there are always two or more while checked
    @Published var compareSelection: [URL] = [] {
        didSet {
            // Give each newly checked image its own ID, and drop the IDs of unchecked ones
            var ids = compareIDs.filter { compareSelection.contains($0.key) }
            for url in compareSelection where ids[url] == nil { ids[url] = UUID() }
            compareIDs = ids
        }
    }
    /// An ID for each compared image that stays the same when it's renamed or overwritten
    /// (the compare view keeps its view, zoom and position by this ID)
    private(set) var compareIDs: [URL: UUID] = [:]

    /// Moves the compared images' IDs to their new URLs (call before changing compareSelection for a rename or move).
    /// An ID whose new URL is nil is dropped
    func moveCompareIDs(_ newURL: (URL) -> URL?) {
        compareIDs = compareIDs.compactMapKeys(newURL)
    }

    /// The window to show warnings on as sheets (the image window, not the Settings panel or the like)
    private var alertWindow: NSWindow? { viewerWindow ?? NSApp.keyWindow ?? NSApp.mainWindow }

    var currentURL: URL? {
        guard let index, files.indices.contains(index) else { return nil }
        return files[index]
    }

    // MARK: - Opening

    func isSupported(_ url: URL) -> Bool {
        guard url.isFileURL,
              Self.supportedExtensions.contains(url.pathExtension.lowercased()) else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    /// Asks whether to discard the edits when another image is opened while editing (nil shows the dialog).
    /// Tests set it to answer without a dialog
    var discardEditsConfirmation: (() -> Bool)?
    /// Whether the app quits once every file being written is saved (quitting was asked meanwhile)
    var quitsAfterSaving = false
    /// How many files chosen in a save panel (Save As, Resize Image, the edited copy) are still being written.
    /// Quitting waits for them, so a large image isn't cut off halfway and its hidden temporary file left in the folder
    var savesInProgress = 0
    /// Answers a postponed request to quit (nil answers the app). Tests set it to see the answer
    var answerTermination: ((Bool) -> Void)?

    /// Whether to add opened files to Recent Items (false in tests,
    /// so temporary test files don't appear in Recent Items)
    var addsToRecentDocuments = true

    /// The last opened file and when (to ignore the second of two identical requests in a row)
    private var lastOpened: (url: URL, time: TimeInterval)?

    @discardableResult
    func open(url: URL) -> Bool {
        let url = url.standardizedFileURL
        // When opened from Finder, it may arrive at both the AppDelegate and SwiftUI (onOpenURL)
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastOpened, last.url == url, now - last.time < 1 { return true }
        lastOpened = (url, now)
        // Measure the second from when this open finishes too: asking whether to discard edits waits for the user,
        // and the second delivery arrives after that
        defer { lastOpened = (url, ProcessInfo.processInfo.systemUptime) }
        guard isSupported(url) else {
            showUnsupportedAlert(for: url)
            return false
        }
        // Don't open hidden files (names starting with "." or hidden in Finder); they aren't listed either
        guard !Self.isHidden(url) else {
            showHiddenFileAlert(for: url)
            return false
        }
        // Don't open files that aren't on the Mac, such as in iCloud Drive
        guard Self.isDownloaded(url) else {
            showNotDownloadedAlert(for: url, removedFromList: false)
            return false
        }
        // Which file is checked, read before it's read: if another file takes its name after that, the check
        // doesn't count for it (it's checked again once the listing records it)
        let opened = Self.fileStamp(of: url)
        // Don't open images that can't be read, even with a supported extension
        guard Self.isReadableImage(url) else {
            // The shown image itself (e.g. opened again after another file replaced it): remove it from the list here,
            // as showing it would, so the check under way for it finds it gone and doesn't warn a second time
            if !isEditing, let shown = currentURL,
               shown.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path {
                stopSlideshow()
                reject(shown)
                showUnreadableAlert(for: url, removedFromList: true)
            } else {
                showUnreadableAlert(for: url, removedFromList: false)
            }
            return false
        }
        // Opening another image while editing ends the editing (asking first if there are edits)
        guard endEditingBeforeOpening() else { return false }
        // Opening an image while comparing ends the comparison, so the opened image is shown
        compareSelection = []
        // The image opened now isn't replaced by one put back from the Trash when the next reread lists it
        restoredImage = nil
        // Opening an image stops the slideshow (and leaves full screen), whether the folder is local or on the network.
        // A slideshow about to start (returning from zoom) is for the image that was shown, so it's cancelled too
        stopSlideshow()
        let name = url.lastPathComponent
        let folder = url.deletingLastPathComponent()
        let isSameFolder = isWatchedFolder(folder)
        // When reopening an image in the same folder, keep the records of removed images and checked images
        // (so removed images don't briefly reappear and content checks don't start over)
        if !isSameFolder {
            rejectedFiles = [:]
            validatedFiles = [:]
            listedLinkNames = []
            // On-screen rotations are remembered within a folder. Those of the folder left are forgotten, so whether they
            // come back doesn't depend on whether the new folder's list happens to change (which drops them), and a
            // file that replaces one of those images meanwhile doesn't take its rotation
            rotations = [:]
        }
        // An image opened through a symbolic link is listed (other links in the folder aren't)
        if Self.isSymbolicLink(url) { listedLinkNames.insert(name) }
        // An image the user opened is listed again, even if it had been removed from the list
        rejectedFiles = rejectedFiles.filter { $0.key.lastPathComponent != name }
        // Also one removed under a name in another letter case on the usual case-insensitive disks, where a path typed
        // by hand opens the same file (on a case-sensitive disk it's another file, which stays removed). Done here, not
        // only where the listing finds it (applyOpenedListing), so it's listed again also when the folder can't be
        // listed now and is reread later
        // Read once here (a file server's volume is asked on the main actor) and used again when the listing is applied
        let caseSensitive = namesAreCaseSensitive(folder)
        if !caseSensitive {
            rejectedFiles = rejectedFiles.filter {
                $0.key.lastPathComponent.compare(name, options: .caseInsensitive) != .orderedSame
            }
        }

        // For the same folder, keep watching as is (unless the watcher no longer watches it, e.g. after an eject).
        // Watched before it's listed: a change made while it's being listed then still brings a reread (a change
        // made after the listing but before the watcher started would be missed until the next one)
        if !isSameFolder || !isWatchingFolder(folder) {
            watchFolder(folder)
        }
        // If a reread requested by the watcher is in progress, don't use its result (the folder is read here anew)
        refreshGeneration += 1
        openGeneration += 1
        checksFilesInBackground = listsFolderInBackground(folder)
        if checksFilesInBackground {
            // Listing a network folder can take seconds, so show the opened image alone first
            // and add the other images when the folder has been listed in the background
            isListingOpenedFolder = true
            showOpenedImageAlone(url, checked: opened)
            listOpenedFolderInBackground(folder, opened: url, checked: opened, caseSensitive: caseSensitive)
        } else {
            isListingOpenedFolder = false
            refreshSkippedWhileListing = false
            applyOpenedListing(Self.listFolder(folder, includingLinks: listedLinkNames), opened: url, checked: opened,
                               caseSensitive: caseSensitive)
        }
        validateFilesInBackground()
        // Listed under Recent Items in the Dock icon's context menu
        if addsToRecentDocuments {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }
        return true
    }

    /// A number to ignore a background listing of an opened image's folder once another image has been opened
    private var openGeneration = 0

    /// Whether the opened image's folder is listed in the background (folders on network volumes, such as file servers).
    /// Folders on the Mac and external disks are listed right away. Tests replace it
    var listsFolderInBackground: (URL) -> Bool = { !ViewerModel.isOnLocalVolume($0) }

    /// Whether the shown folder is one listed in the background (on a network volume), so the shown image's file is
    /// also looked up in the background: a file server that stopped answering would otherwise freeze the window on
    /// every move to another image, until the request times out
    var checksFilesInBackground = false

    /// Whether the shown image's file is being looked up in the background (at most one at a time, so a server that
    /// stopped answering doesn't tie up a thread for each move)
    var isLookingUpCurrentFile = false
    /// Whether the shown image was asked to be checked again while a lookup was under way (e.g. a reread found it
    /// changed). The lookup's result may predate that, so it's looked up again when the lookup is done
    var currentFileRecheckRequested = false

    /// Looks up the shown image's file. Tests replace it (to see that the window doesn't wait for it)
    var looksUpCurrentFile: @Sendable (CurrentFileLookup) -> CurrentFileState = { ViewerModel.currentFileState(of: $0) }

    /// Whether names in the folder are case-sensitive, so `C.png` and `c.png` are two files. Tests replace it
    var namesAreCaseSensitive: (URL) -> Bool = { ViewerModel.namesAreCaseSensitive(in: $0) }

    /// Whether the folder's volume tells names apart by letter case. If it can't be told, not: the usual setting on
    /// Mac disks and file servers. Read afresh: a URL keeps the resource values it read before
    nonisolated static func namesAreCaseSensitive(in folder: URL) -> Bool {
        let fresh = URL(fileURLWithPath: folder.path)
        return (try? fresh.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames ?? false
    }

    /// Set by tests to note the warnings `showWarning` would show, instead of showing them (a sheet, or a dialog that
    /// waits for a click, would hold up the tests)
    var notesWarning: ((String) -> Void)?

    /// Checks whether the image to show can be read (runs in the background). Tests replace it, e.g. to hold a check
    /// until the file it read has been replaced
    var checksImageToShow: @Sendable (URL) -> Bool = { ViewerModel.isReadableImage($0) }

    /// Lists the folder when it's reread after a change (runs in the background). Tests replace it, e.g. to return a
    /// listing taken earlier, as a reread that had already listed the folder would
    var listsFolderForReread: @Sendable (URL, Set<String>) -> FolderListing? = {
        ViewerModel.listFolder($0, includingLinks: $1)
    }

    /// Whether the folder is on a volume of this Mac (including external disks). false for network volumes
    nonisolated static func isOnLocalVolume(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
    }

    /// Shows the opened image alone until its folder has been listed
    /// - Parameter checked: The file whose content was checked when it was opened
    private func showOpenedImageAlone(_ url: URL, checked: FileStamp) {
        files = [url]
        // The opened file's identifier and date, as read when it was opened (as the listing records them: for a
        // symbolic link, the target's date). Without the identifier, a file that replaced the one shown before under
        // the same name and date would pass for it until the listing is done, and then for the same image again
        // The removed images' identifiers are kept: the listing tells by them whether another file replaced one
        // with the same date (see releaseRejectedFiles)
        fileIdentifiers = fileIdentifiers.filter { rejectedFiles[$0.key] != nil }
        if let identifier = checked.identifier { fileIdentifiers[url] = identifier }
        modificationDates = checked.date == .distantPast ? [:] : [url: checked.date]
        validatedFiles[url] = checked   // The opened file has been checked
        stopSlideshow()
        index = 0
    }

    /// Lists the opened image's folder in the background and adds the other images.
    /// Nothing changes if another image was opened meanwhile. If the opened image was removed meanwhile (moved to the
    /// Trash, or found missing or unreadable), the folder's other images are shown, starting with the one after it
    /// - Parameter caseSensitive: Whether names in the folder are case-sensitive, as read when the image was opened
    private func listOpenedFolderInBackground(_ folder: URL, opened url: URL, checked: FileStamp, caseSensitive: Bool) {
        let generation = openGeneration
        Task { [weak self] in
            let links = self?.listedLinkNames ?? []
            let listing = await Task.detached(priority: .userInitiated) {
                ViewerModel.listFolder(folder, includingLinks: links)
            }.value
            guard let self, generation == self.openGeneration else { return }
            self.isListingOpenedFolder = false
            if let listing, self.currentURL == url {
                // Keep the rotation set while the folder was being listed (also when the image was renamed meanwhile)
                let turns = self.rotations[url]
                self.applyOpenedListing(listing, opened: url, checked: checked, caseSensitive: caseSensitive,
                                        identifier: self.fileIdentifiers[url])
                if let turns, let current = self.currentURL {
                    self.rotations[current] = turns
                    if current != url { self.rotations[url] = nil }
                }
                self.validateFilesInBackground()
            } else if let listing, self.files.isEmpty {
                self.applyListing(listing, withoutRemoved: url)
                self.validateFilesInBackground()
            }
            // Reread the folder if it changed while it was being listed
            if self.refreshSkippedWhileListing {
                self.refreshSkippedWhileListing = false
                self.scheduleRefresh()
            }
        }
    }

    /// Lists the images of the opened image's folder after the opened image was removed from the list while the folder
    /// was being listed, and shows the image after it (in name order), as removing it from the whole list would.
    /// The listing may have been taken before the removal, so the removed image is left out by its name
    /// (internal so tests can use it)
    func applyListing(_ listing: FolderListing, withoutRemoved url: URL) {
        let name = url.lastPathComponent
        // The listed URL of the removed image (the listing spells the folder as found on disk, e.g. /private/var)
        let removed = listing.files.first { $0.lastPathComponent == name }
            ?? listing.files.first { $0.lastPathComponent.compare(name, options: .caseInsensitive) == .orderedSame }
        // An image that couldn't be moved to the Trash or read stays out of the list under its listed URL too
        if let removed, let date = rejectedFiles.removeValue(forKey: url) { rejectedFiles[removed] = date }
        // Before the identifiers are replaced, which would hide a removed image another file replaced meanwhile
        releaseRejectedFiles(changedIn: listing)
        let list = listing.files.filter { $0 != removed && rejectedFiles[$0] == nil }
        let listed = Set(list)
        files = list
        fileIdentifiers = listing.identifiers
        modificationDates = listing.dates.filter { listed.contains($0.key) }
        validatedFiles = validatedFiles.filter { listed.contains($0.key) }
        if files.count < 2 { stopSlideshow() }
        guard !list.isEmpty else {
            index = nil
            showThumbnails = false
            return
        }
        let after = list.firstIndex { $0.lastPathComponent.localizedStandardCompare(name) == .orderedDescending }
        index = after ?? list.count - 1
    }

    /// Lists the images of the opened image's folder and shows the opened image among them.
    /// Checks of other images made before are kept: each counts only while the listing records the file it read
    /// (see `FileStamp`), so a file that took a checked one's name meanwhile is checked again
    /// - Parameter checked: The file whose content was checked when it was opened. It counts as checked only if the
    ///   listing records that same file (another may have taken its name meanwhile, e.g. while listing a network folder)
    /// - Parameter caseSensitive: Whether names in the folder are case-sensitive, as read when the image was opened
    ///   (not asked again here: for a file server, that would wait on it on the main actor)
    /// - Parameter identifier: The opened file's identifier read when it was opened, for a folder listed in the
    ///   background: if the image was renamed meanwhile, it's shown under its new name (found as a folder reread would)
    /// (internal so tests can use it)
    func applyOpenedListing(_ listing: FolderListing?, opened url: URL, checked: FileStamp, caseSensitive: Bool,
                            identifier: UInt64? = nil) {
        let name = url.lastPathComponent
        let all = listing?.files ?? []
        let identifiers = listing?.identifiers ?? [:]
        // Before the identifiers are replaced, which would hide a removed image another file replaced meanwhile
        if let listing { releaseRejectedFiles(changedIn: listing) }
        // The opened image in the listing: by its exact name first
        var found = all.first { $0.lastPathComponent == name }
        // Then, for a folder listed in the background, under the name it was renamed to meanwhile
        // (among the images not removed from the list, as a folder reread would find it)
        if found == nil, let identifier, listing != nil {
            let tracker = FileTracker(from: ListedFiles(files: [url], identifiers: [url: identifier]),
                                      to: ListedFiles(files: all.filter { rejectedFiles[$0] == nil },
                                                      identifiers: identifiers))
            found = tracker.location(of: url)
        }
        // Last, ignoring letter case, on the usual case-insensitive disks: a path typed by hand can differ from the name
        // there and still open the same file (also after it was saved over, under a new identifier). On a case-sensitive
        // disk a name differing only in case is another file, perhaps one removed from the list, so it isn't taken
        // (a name written with accents composed differently is still found above: Swift compares those as equal)
        if found == nil, !caseSensitive {
            found = all.first { $0.lastPathComponent.compare(name, options: .caseInsensitive) == .orderedSame }
        }
        // The opened image is listed again even if it had been removed, under the name the listing gives it
        if let found { rejectedFiles[found] = nil }
        var list = all.filter { rejectedFiles[$0] == nil }
        var dates = listing?.dates ?? [:]
        var i = found.flatMap { list.firstIndex(of: $0) }
        let shownAlone = i == nil
        if shownAlone {
            // If the folder can't be listed (e.g. because of the sandbox), show the image alone, with the date read
            // when it was opened (as the listing records it: for a symbolic link, the target's), so its check counts
            list.append(url)
            i = list.count - 1
            if checked.date != .distantPast {
                dates[url] = checked.date
            } else {
                dates.merge(Self.modificationDates(of: [url])) { _, new in new }
            }
        }
        files = list
        let listed = Set(list)
        // (without a listing, the removed images' identifiers are kept for the next reread to compare)
        fileIdentifiers = listing?.identifiers ?? fileIdentifiers.filter { rejectedFiles[$0.key] != nil }
        // The image shown alone keeps the identifier read when it was opened, as showOpenedImageAlone does. Without it
        // the check wouldn't count (the stamps differ), so the image would be read again at once, and a file saved
        // over it, e.g. while Move to Trash is being confirmed, couldn't be told from it
        if shownAlone, let identifier = checked.identifier { fileIdentifiers[url] = identifier }
        modificationDates = dates.filter { listed.contains($0.key) }
        validatedFiles = validatedFiles.filter { listed.contains($0.key) }
        if let i {
            validatedFiles[list[i]] = checked   // The opened file has been checked
        }
        // If the new list has only one image, the slideshow can't continue
        if files.count < 2 { stopSlideshow() }
        index = i
    }

    func openPanel() {
        callOffSlideshowStart()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.supportedTypes
        // The panel keeps its delegate weakly, so hold it until the panel closes
        let filter = OpenPanelFilter()
        panel.delegate = filter
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        let response = panel.runModal()
        withExtendedLifetime(filter) {}
        if response == .OK, let url = panel.url {
            open(url: url)
        }
    }

    nonisolated static func modificationDates(of urls: [URL]) -> [URL: Date] {
        var dates: [URL: Date] = [:]
        for url in urls {
            if let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                dates[url] = date
            }
        }
        return dates
    }

    /// The item's own file identifier, without following a symbolic link (fileIdentifier mixes in its target's),
    /// read afresh; nil if nothing is there, while a link that points nowhere still has one.
    /// Put Back compares it: a relative link moved to the Trash no longer reaches its target
    /// A folder's identity: its volume and its file number there (a file number alone repeats across volumes, so a
    /// folder on another disk could be taken for it)
    struct FolderIdentity: Equatable {
        let device: Int32
        let inode: UInt64
    }

    /// The identity of the folder at that location, not following a symbolic link (nil if there's none)
    nonisolated static func folderIdentity(of url: URL) -> FolderIdentity? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FolderIdentity(device: info.st_dev, inode: UInt64(info.st_ino))
    }

    nonisolated static func itemIdentifier(of url: URL) -> UInt64? {
        (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileIdentifierKey]))?.fileIdentifier
    }

    /// The identifier of the file now at that location, as the folder listing records it (for a symbolic link, the
    /// link's own combined with its target's: see `linkIdentifier`). nil if there's none.
    /// Read afresh: a URL keeps the resource values it read before, which would
    /// still name the file that was there
    nonisolated static func fileIdentifier(of url: URL) -> UInt64? {
        let fresh = URL(fileURLWithPath: url.path)
        guard let values = try? fresh.resourceValues(forKeys: [.fileIdentifierKey, .isSymbolicLinkKey]),
              let identifier = values.fileIdentifier else { return nil }
        guard values.isSymbolicLink == true else { return identifier }
        let target = (try? fresh.resolvingSymlinksInPath().resourceValues(forKeys: [.fileIdentifierKey]))?.fileIdentifier
        return linkIdentifier(link: identifier, target: target)
    }

    /// The identifier recorded for a listed symbolic link: the link's own, combined with its target's. The link's
    /// keeps it a separate image from its target (and follows it when renamed); the target's notices when another file
    /// replaces the target (the link and the date, which is the target's, would otherwise stay the same)
    nonisolated static func linkIdentifier(link: UInt64, target: UInt64?) -> UInt64 {
        guard let target else { return link }
        // Mixed so that a link's identifier doesn't equal another file's inode
        return (link &* 0x9E37_79B9_7F4A_7C15) ^ (target &+ 0x632B_E59B_D9B4_E019)
    }

    /// Which file is at that location now, as the folder listing records it (for a symbolic link, the target's date)
    nonisolated static func fileStamp(of url: URL) -> FileStamp {
        let fresh = URL(fileURLWithPath: url.path)
        let dated = isSymbolicLink(fresh) ? fresh.resolvingSymlinksInPath() : fresh
        let date = (try? dated.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return FileStamp(date: date ?? .distantPast, identifier: fileIdentifier(of: fresh))
    }

    /// Which file is listed under that name now (the file a content check must have read to count)
    func listedStamp(of url: URL) -> FileStamp {
        FileStamp(date: modificationDates[url] ?? .distantPast, identifier: fileIdentifiers[url])
    }

    /// Whether the file is hidden (name starts with "." or hidden in Finder)
    nonisolated static func isHidden(_ url: URL) -> Bool {
        if url.lastPathComponent.hasPrefix(".") { return true }
        return (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true
    }

    private func showHiddenFileAlert(for url: URL) {
        showWarning(String(localized: "“\(url.lastPathComponent)” can’t be opened because it’s a hidden file."))
    }

    /// Shows a warning with only an OK button.
    /// - Parameter asSheet: If true, shows it as a sheet on the image window (as a dialog when there's no window
    ///   or another sheet is shown). If false, always as a dialog
    func showWarning(_ message: String, informativeText: String? = nil, asSheet: Bool = true) {
        if let notesWarning {
            notesWarning(message)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        if let informativeText { alert.informativeText = informativeText }
        alert.addButton(withTitle: String(localized: "OK"))
        if asSheet, let window = alertWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func showUnsupportedAlert(for url: URL) {
        let alert = NSAlert()
        alert.messageText = String(localized: "This file can’t be opened")
        alert.informativeText = String(localized: "“\(url.lastPathComponent)” is not a supported format.")
            + "\n" + String(localized: "Supported formats: GIF, JPEG, JPEG XL, PNG, SVG, ICO, ICNS, WebP, HEIC, HEIF, AVIF, TIFF, BMP, JPEG 2000, PSD, TGA, RAW")
        alert.runModal()
    }

    // MARK: - Navigation and selection

    /// Whether the shown image may change: not during a slideshow, while comparing (so the compared images don't
    /// change), while editing, or while a sheet is shown (its menu shortcuts would otherwise switch the image behind
    /// it). Moving between images, and showing or trashing again an image put back from the Trash, all follow it
    var canChangeShownImage: Bool { !isSlideshowRunning && !isComparing && !isEditing && !isSheetShown }

    /// During a slideshow, moving to the previous or next image isn't possible from keys, buttons or menus.
    /// Not while comparing either (so the compared images don't change)
    /// Moving from keys, menus, swipes or the thumbnail strip closes the Exif popover
    /// Not while a sheet is shown either (its menu shortcuts would otherwise switch the image behind it)
    func next() {
        guard canChangeShownImage else { return }
        restoredImage = nil   // As in select(_:)
        if step(1) { closeExif() }
    }
    func previous() {
        guard canChangeShownImage else { return }
        restoredImage = nil
        if step(-1) { closeExif() }
    }

    /// Moves to the first image in the list (Home). The same conditions as Previous apply
    func first() {
        guard canChangeShownImage else { return }
        restoredImage = nil
        if jump(to: 0) { closeExif() }
    }

    /// Moves to the last image in the list (End). The same conditions as Next apply
    func last() {
        guard canChangeShownImage else { return }
        restoredImage = nil
        if jump(to: files.count - 1) { closeExif() }
    }

    /// Moves to an end of the list. false if there's no image or it's already shown.
    /// A missing image found there is skipped inward (toward the other end), as nothing lies beyond an end
    private func jump(to target: Int) -> Bool {
        guard let current = index, files.indices.contains(target), target != current else { return false }
        let direction = target > current ? 1 : -1
        // The first image is skipped forward if missing, and the last one backward
        lastStepDirection = target == 0 ? 1 : -1
        // Holding Home or End repeats the key: switch right away, as when stepping through with a held key
        if isNavigationKeyRepeat {
            canvas?.cancelTransition()
        } else {
            canvas?.prepareSlide(direction: direction)
        }
        index = target
        return true
    }

    /// Whether there's a next image (false at the last image; it doesn't loop within the folder)
    var canGoNext: Bool {
        guard !isComparing, !isEditing, let index else { return false }
        return index < files.count - 1
    }

    /// Whether there's a previous image (false at the first image)
    var canGoPrevious: Bool {
        guard !isComparing, !isEditing, let index else { return false }
        return index > 0
    }

    /// Moves to the previous or next image. Stops at the ends and doesn't wrap to the other end
    @discardableResult
    private func step(_ delta: Int, slides: Bool = true) -> Bool {
        guard let current = index else { return false }
        let target = current + delta
        guard files.indices.contains(target) else { return false }
        lastStepDirection = delta < 0 ? -1 : 1
        // Switch with a sideways slide (for a swipe, the canvas has already prepared the slide).
        // When holding a key to step through images, switch right away without animating
        // (⌃N / ⌃P go through the menu, so their key repeats are found from the current event)
        let isKeyRepeat = isNavigationKeyRepeat
            || NSApp?.currentEvent.map { $0.type == .keyDown && $0.isARepeat } == true
        if isKeyRepeat {
            canvas?.cancelTransition()
        } else if slides {
            canvas?.prepareSlide(direction: delta)
        }
        index = target
        return true
    }

    /// Whether the UI is in a right-to-left language (such as Arabic).
    /// Then left and right are swapped on screen, and Next is on the left
    var isRightToLeft: Bool {
        NSApp.userInterfaceLayoutDirection == .rightToLeft
    }

    /// The image a trackpad swipe can move to (1 = next, -1 = previous). nil during a slideshow or at the ends
    func neighborForSwipe(_ direction: Int) -> (url: URL, modified: Date?, identity: UInt64?, quarterTurns: Int)? {
        guard !isSlideshowRunning, !isComparing, let index, files.indices.contains(index + direction) else { return nil }
        let url = files[index + direction]
        return (url, modificationDates[url], fileIdentifiers[url], rotations[url] ?? 0)
    }

    /// The neighboring images to prefetch (next and previous). During a slideshow, the one after the last is the first
    func prefetchCandidates() -> [(url: URL, modified: Date?, identity: UInt64?)] {
        // The index may be out of the list's range, e.g. right after the folder's contents shrank
        guard let index, files.indices.contains(index), files.count > 1 else { return [] }
        var indices = [index + 1, index - 1]
        if isSlideshowRunning { indices[0] = (index + 1) % files.count }
        var seen: Set<URL> = [files[index]]
        return indices.compactMap { i in
            guard files.indices.contains(i), seen.insert(files[i]).inserted else { return nil }
            return (files[i], modificationDates[files[i]], fileIdentifiers[files[i]])
        }
    }

    /// Moves to the previous or next image with a trackpad swipe. true if it moved
    func swipe(_ direction: Int) -> Bool {
        guard !isSlideshowRunning, !isComparing else { return false }
        guard step(direction < 0 ? -1 : 1, slides: false) else { return false }
        restoredImage = nil   // As in select(_:)
        closeExif()
        return true
    }

    /// The direction of the last move (1 = next, -1 = previous). Used to keep going the same way when skipping missing files
    var lastStepDirection = 1

    /// Shows the image chosen in the thumbnail strip (the strip stays open)
    func select(_ i: Int) {
        guard !isSlideshowRunning, files.indices.contains(i) else { return }
        // An image chosen now isn't replaced by one put back from the Trash when the next reread lists it
        restoredImage = nil
        // Slide in the Next direction for images later in the list, and the Previous direction for earlier ones
        if let current = index, current != i {
            canvas?.prepareSlide(direction: i > current ? 1 : -1)
            // If the chosen image turns out to be missing, skip onward in the same direction
            lastStepDirection = i > current ? 1 : -1
        }
        if index != i { closeExif() }
        index = i
    }

    /// When a thumbnail is clicked. While images are checked for comparison, toggles its check.
    /// Otherwise, shows that image
    func thumbnailTapped(_ i: Int) {
        guard files.indices.contains(i) else { return }
        if compareSelection.isEmpty {
            select(i)
        } else {
            toggleCompare(files[i])
        }
    }

    /// Shows or hides the thumbnail strip. Disabled during a slideshow
    /// (the strip isn't shown in full screen, so it's also disabled there, so it doesn't toggle unseen)
    func toggleThumbnails() {
        // Also available in full screen (the thumbnail strip is overlaid on the image)
        // Not while editing either (the strip is behind the editor, and would be found changed when editing ends)
        guard !files.isEmpty, !isSlideshowRunning, !isSheetShown, !isEditing else { return }
        showThumbnails.toggle()
        // When the thumbnails appear, close the Exif popover
        if showThumbnails { closeExif() }
    }

    // MARK: - Trash

    /// Saves true when "Do not show this message again" is checked.
    /// Shared with "Ask before moving files to the Trash" in Settings (true means don't ask)
    nonisolated static let skipTrashConfirmationKey = "ArnuoSkipTrashConfirmation"

    /// Shows a confirmation dialog, then moves the image to the Trash
    func moveToTrash() {
        // Disabled during a slideshow (both the toolbar button and ⌘Delete in the menu)
        // Disabled while comparing too (it's unclear which image to move)
        guard canExport, let url = currentURL else { return }
        callOffSlideshowStart()
        // One image per press: ignore key repeats of ⌘Delete that reach the menu (e.g. from a sheet or a text field,
        // which the key handler doesn't see), and don't ask again while the confirmation is shown
        if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        guard alertWindow?.attachedSheet == nil else { return }
        if UserDefaults.standard.bool(forKey: Self.skipTrashConfirmationKey) {
            trash(url)
            return
        }
        confirmTrash(url)
    }

    /// Asks whether to move the image to the Trash, then moves it
    private func confirmTrash(_ url: URL) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Move “\(url.lastPathComponent)” to the Trash?")
        alert.informativeText = String(localized: "You can restore it from the Trash in the Finder.")
        alert.addButton(withTitle: String(localized: "Move to Trash")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))   // Esc also closes it
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don’t show this warning again")

        // The file may be renamed (or its folder moved) while the confirmation is shown, so find it again afterwards
        let listedThen = listedFiles
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on {
                UserDefaults.standard.set(true, forKey: Self.skipTrashConfirmationKey)
            }
            guard let self else { return }
            // Where the image is listed now (its new name if it was renamed meanwhile), found before
            // confirmedTrashTarget notes a file that replaced it there
            let shown = self.listedURL(of: url, listedThen: listedThen) ?? url
            guard let target = self.confirmedTrashTarget(of: url, listedThen: listedThen) else {
                // Another file took its name meanwhile (e.g. another app saved over it, also after it was renamed):
                // it isn't the image that was confirmed, so ask again for the file now under that name rather than
                // moving it without asking
                if self.files.contains(shown), self.currentURL == shown {
                    DispatchQueue.main.async { [weak self] in self?.confirmTrash(shown) }
                }
                return
            }
            self.trash(target)
        }
        if let window = alertWindow {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    /// Where the image confirmed for Move to Trash is now (found again with `listedURL`). nil if it's no longer
    /// listed, or if its name now holds another file, which isn't the image that was confirmed.
    /// The listed identifiers catch up with the folder only at the next reread, which waits for changes to settle,
    /// so the file itself is checked too: one saved over the image shortly before is noted as replacing it
    /// (internal so tests can use it)
    func confirmedTrashTarget(of url: URL, listedThen: ListedFiles) -> URL? {
        guard let found = listedURL(of: url, listedThen: listedThen) else { return nil }
        if let then = listedThen.identifiers[url],
           let now = Self.fileIdentifier(of: locationAfterFolderMove(of: found)), now != then {
            noteReplacedFile(found, identifier: now)
            return nil
        }
        return found
    }

    /// The listed images and their file identifiers now (to find an image again after the folder changes)
    var listedFiles: ListedFiles { ListedFiles(files: files, identifiers: fileIdentifiers) }

    /// Where an image listed earlier is now: the same URL, or the one it was renamed to (judged by FileTracker,
    /// as the folder reread does). nil if it's no longer listed, or if its name now holds a file saved anew
    /// (internal so tests can use it)
    /// - Parameter listedThen: The listed images when the action began
    func listedURL(of url: URL, listedThen: ListedFiles) -> URL? {
        guard let location = FileTracker(from: listedThen, to: listedFiles).location(of: url) else { return nil }
        // The image stays at its name, but the name holds a new file (saved over by another app):
        // it isn't the image the action was for
        if location == url, let then = listedThen.identifiers[url], let now = fileIdentifiers[url], then != now {
            return nil
        }
        return location
    }

    /// Moves an image to the Trash (internal so tests can use it)
    func trash(_ url: URL) {
        let location = locationAfterFolderMove(of: url)
        // The item's own identifier, read from the disk also when the image isn't listed (e.g. Redo of an image put back
        // into a folder that isn't open): Put Back checks it, so another file later at the Trash location isn't taken
        // for it. For a symbolic link, the link's own: a relative link's target no longer resolves in the Trash
        let identifier = Self.itemIdentifier(of: location)
        let inTrash: URL?
        do {
            inTrash = try movesItemToTrash(location)
        } catch {
            // Even if it fails, remove the image from the list (the file remains, so remember it so it isn't listed again)
            showTrashFailedAlert(for: url, error: error)
            reject(url)
            return
        }
        playTrashSound()   // Play the sound only when it was moved to the Trash (not when it failed or was cancelled)
        removeFromList(url)
        // A reread already under way may have listed the folder before the move, and would put the image back
        discardPendingReread()
        if let inTrash {
            registerPutBack(TrashedImage(original: location, inTrash: inTrash, identifier: identifier,
                                         folder: Self.folderIdentity(of: location.deletingLastPathComponent())))
        }
    }

    /// Moves a file to the Trash, and returns where it is in the Trash (nil if that isn't known).
    /// Tests replace it, so they don't fill the real Trash
    var movesItemToTrash: (URL) throws -> URL? = {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: $0, resultingItemURL: &resulting)
        return resulting as URL?
    }

    // MARK: - Put back from the Trash

    /// An image moved to the Trash, for Undo to put it back where it was
    struct TrashedImage {
        /// Where the file was
        var original: URL
        /// Where it is in the Trash
        var inTrash: URL
        /// Its file identifier when it was moved (a file at the Trash location with another one isn't the image)
        var identifier: UInt64?
        /// Its folder's identity when it was moved: if that's the watched folder, the image goes back to wherever
        /// the folder is now (renamed or moved meanwhile), not to the path it had
        var folder: FolderIdentity?
    }

    /// The undo manager that Move to Trash registers with: the image window's, so Edit > Undo (⌘Z) puts the image
    /// back, while text fields in sheets keep their own. Tests set `testUndoManager`, as they have no window
    var trashUndoManager: UndoManager? { testUndoManager ?? viewerWindow?.undoManager }
    /// The undo manager tests use in place of the window's
    var testUndoManager: UndoManager?

    /// The image put back from the Trash, to show once the folder reread lists it
    var restoredImage: URL?

    /// Takes Edit > Undo and Redo while editing (see `MarkupUndoResponder`). Kept here: the responder chain doesn't
    /// keep it
    lazy var markupUndoResponder = MarkupUndoResponder(model: self)

    /// Registers Undo for Move to Trash (Edit > Undo, ⌘Z). The action is named for apps that show it, although
    /// the Edit menu of a SwiftUI app keeps the plain title
    private func registerPutBack(_ item: TrashedImage) {
        registerTrashUndo { $0.putBack(item) }
    }

    /// Registers an action of Move to Trash's Undo and Redo (on the undo stack, or on the redo stack while undoing),
    /// named for it. The action gets the model as its target, so it doesn't keep the model alive
    @discardableResult
    private func registerTrashUndo(_ action: @escaping @MainActor (ViewerModel) -> Void) -> Bool {
        guard let undoManager = trashUndoManager else { return false }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { action(model) }
        }
        undoManager.setActionName(String(localized: "Move to Trash"))
        return true
    }

    /// Puts an image back from the Trash where it was, like Finder's Put Back, and shows it once the folder lists it.
    /// Redo moves it to the Trash again, without asking (as in Finder).
    /// Warns, and changes nothing, if it's no longer in the Trash or another file has taken its name
    func putBack(_ item: TrashedImage) {
        // While editing, Undo is the markup's (SPEC §12). MarkupUndoResponder normally takes it first, but the
        // responder chain can still send it here (e.g. the window became first responder after its focused control
        // went away), so the markup is undone here too and Put Back is kept for afterwards
        if let session = editSession {
            if !session.isSaving, !session.settings.strokes.isEmpty || session.currentStroke != nil {
                session.undoStroke()
            } else {
                NSSound.beep()
            }
            keepUndo(item)
            return
        }
        let (original, isInWatchedFolder) = putBackLocation(of: item)
        var item = item
        item.original = original
        let name = item.original.lastPathComponent
        func refuse(_ reason: String) {
            showWarning(String(localized: "“\(name)” couldn’t be put back."), informativeText: reason)
        }
        // Not if the Trash location now holds another file (e.g. the image was emptied from the Trash and another
        // file with the same name moved there): the identifier tells
        guard let found = Self.itemIdentifier(of: item.inTrash),
              item.identifier == nil || found == item.identifier else {
            refuse(String(localized: "It’s no longer in the Trash."))
            return
        }
        // Another file has taken its name meanwhile: don't replace it
        // (a link there that points nowhere counts too, so this asks for the item itself)
        if Self.itemIdentifier(of: item.original) != nil {
            refuse(String(localized: "Another item with the same name is already in its folder."))
            return
        }
        do {
            try FileManager.default.moveItem(at: item.inTrash, to: item.original)
        } catch {
            refuse(error.localizedDescription)
            return
        }
        // Redo moves it to the Trash again (registered while undoing, so it goes on the redo stack)
        registerTrashAgain(item)
        showPutBackImage(item.original, isInWatchedFolder: isInWatchedFolder)
    }

    /// Where an image goes back to: into the watched folder where it is now, if the image came from it (by the
    /// folder's identifier: it may have been renamed or moved since, before or after Arnuo followed it); otherwise
    /// the path it had. Also whether that's the watched folder
    private func putBackLocation(of item: TrashedImage) -> (url: URL, isInWatchedFolder: Bool) {
        let folderPath = item.original.deletingLastPathComponent().standardizedFileURL.path
        // Where the watched folder is now is looked up first: until a reread follows a move, watchedFolder still
        // names its old path, which the image's path may also name
        if let folder = item.folder, let watched = watchedFolder {
            let now = movedFolderLocation() ?? watched
            if Self.folderIdentity(of: now) == folder {
                // Its own URL while the folder is still there (as listed), otherwise in the folder's new location
                if now.standardizedFileURL.path == folderPath { return (item.original, true) }
                return (now.appendingPathComponent(item.original.lastPathComponent, isDirectory: false), true)
            }
        }
        return (item.original, isWatchedFolder(item.original.deletingLastPathComponent()))
    }

    /// Shows an image just put back from the Trash: in the open folder once the reread lists it; from another folder,
    /// by opening it. Not while the shown image can't change (a slideshow, comparing, editing or a sheet), and then
    /// the image is only listed
    private func showPutBackImage(_ url: URL, isInWatchedFolder: Bool) {
        if isInWatchedFolder {
            restoredImage = url
            // A reread under way may have listed the folder before the image came back
            discardPendingReread()
        } else if canChangeShownImage {
            open(url: url)
        }
    }

    /// Shows the image put back from the Trash, if this reread listed it (once: a later reread doesn't jump to it)
    func showRestoredImage() {
        guard let url = restoredImage else { return }
        restoredImage = nil
        // By path: an image put back into a folder renamed meanwhile is named by the folder's location, not as listed
        let path = url.standardizedFileURL.path
        guard canChangeShownImage,
              let i = files.firstIndex(where: { $0.standardizedFileURL.path == path }) else { return }
        select(i)
    }

    /// Registers the Redo of Put Back (called while undoing, when registrations go on the redo stack)
    private func registerTrashAgain(_ item: TrashedImage) {
        registerTrashUndo { $0.trashAgain(item) }
    }

    /// Puts a Redo refused for now back on the redo stack, so it can still be chosen once the slideshow, comparison,
    /// editing or sheet is over (UndoManager took it off the stack before calling it). An undo action registered here
    /// (during Redo, registrations go on the undo stack) registers the Redo again when it's undone, and it's undone as
    /// soon as this Redo has finished, from the undo manager's own notification: nothing else can be registered in
    /// between (a later event, such as another Move to Trash, would be undone in its place). The undo stack is left as
    /// it was, and the Redo is back
    private func keepRedo(_ item: TrashedImage) {
        guard let undoManager = trashUndoManager,
              registerTrashUndo({ $0.registerTrashAgain(item) }) else { return }
        whenFinished(.NSUndoManagerDidRedoChange, of: undoManager) { if $0.canUndo { $0.undo() } }
    }

    /// Puts an Undo refused for now (while editing) back on the undo stack, the mirror image of `keepRedo`: a redo
    /// action registered here (during Undo, registrations go on the redo stack) registers Put Back again, and it's
    /// redone as soon as this Undo has finished. The redo stack is left as it was, and the Undo is back
    private func keepUndo(_ item: TrashedImage) {
        guard let undoManager = trashUndoManager,
              registerTrashUndo({ $0.registerPutBack(item) }) else { return }
        whenFinished(.NSUndoManagerDidUndoChange, of: undoManager) { if $0.canRedo { $0.redo() } }
    }

    /// Runs the action once, when the undo manager posts the notification (that its Undo or Redo has finished)
    private func whenFinished(_ name: Notification.Name, of undoManager: UndoManager,
                              _ action: @escaping @MainActor (UndoManager) -> Void) {
        let observer = OneShotObserver()
        observer.token = NotificationCenter.default.addObserver(forName: name, object: undoManager, queue: nil) { note in
            observer.remove()
            guard let undoManager = note.object as? UndoManager else { return }
            MainActor.assumeIsolated { action(undoManager) }
        }
    }

    /// A notification observer that removes itself the first time it's called
    private final class OneShotObserver: @unchecked Sendable {
        var token: NSObjectProtocol?
        func remove() {
            if let token { NotificationCenter.default.removeObserver(token) }
            token = nil
        }
    }

    /// Redo of Put Back: moves the image to the Trash again, as Move to Trash does (registering Undo again).
    /// Not when Move to Trash can't be used (a slideshow, comparing, editing or a sheet: the list would change under
    /// them), and not if it's gone from its place or another file has taken its name meanwhile
    /// (internal so tests can use it)
    func trashAgain(_ item: TrashedImage) {
        guard canChangeShownImage else {
            NSSound.beep()
            keepRedo(item)
            return
        }
        // Where it is now, as for Put Back (the folder may have been renamed or moved since)
        let location = putBackLocation(of: item).url
        guard let found = Self.itemIdentifier(of: location),
              item.identifier == nil || found == item.identifier else { return }
        callOffSlideshowStart()
        restoredImage = nil
        // As listed, if it is: the location may name a folder renamed meanwhile in another spelling, or the folder's
        // new location while the list still has the old one (a reread hasn't followed the move yet)
        let path = location.standardizedFileURL.path
        let name = location.lastPathComponent
        let listed = files.first { $0.standardizedFileURL.path == path }
            ?? files.first { $0.lastPathComponent == name && locationAfterFolderMove(of: $0).standardizedFileURL.path == path }
        trash(listed ?? location)
    }

    /// Where a listed image of the watched folder is now, if the folder was renamed or moved and Arnuo hasn't followed
    /// it yet (the reread waits for changes to settle): the same file under its name in the folder's new location.
    /// Otherwise the URL itself. Without this, Move to Trash right after the folder moved would fail and hide the image
    func locationAfterFolderMove(of url: URL) -> URL {
        // Listed images are the watched folder's (their paths can't be compared with it once it has moved:
        // a path that no longer exists keeps its spelling, e.g. /var or /private/var)
        guard watchedFolder != nil, files.contains(url), !FileManager.default.fileExists(atPath: url.path),
              let moved = movedFolderLocation() else { return url }
        let candidate = moved.appendingPathComponent(url.lastPathComponent)
        // Only the same file (another one may have taken the name in the new location)
        guard let identifier = fileIdentifiers[url], Self.fileIdentifier(of: candidate) == identifier else { return url }
        return candidate
    }

    /// The sound for moving to the Trash (the same as dragging to the Trash in the Dock).
    /// The location of system sound files isn't a published contract.
    /// nil if it's not found (e.g. if a future macOS moves it), and then no sound is played
    private static let trashSound: NSSound? = {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/drag to trash.aif"
        guard FileManager.default.isReadableFile(atPath: path) else { return nil }
        return NSSound(contentsOfFile: path, byReference: true)
    }()

    /// Whether "Play user interface sound effects" is on in System Settings > Sound.
    /// Treated as on (macOS's default) if it can't be read
    private static var userInterfaceSoundsEnabled: Bool {
        let value = CFPreferencesCopyAppValue("com.apple.sound.uiaudio.enabled" as CFString,
                                              kCFPreferencesAnyApplication)
        return (value as? NSNumber)?.boolValue ?? true
    }

    /// Plays the Trash sound (when moving several in a row, stops the previous sound and plays it from the start)
    private func playTrashSound() {
        guard Self.userInterfaceSoundsEnabled, let sound = Self.trashSound else { return }
        sound.stop()
        sound.play()
    }

    /// Warns that moving to the Trash failed
    private func showTrashFailedAlert(for url: URL, error: Error) {
        showWarning(String(localized: "“\(url.lastPathComponent)” couldn’t be moved to the Trash."),
                    informativeText: error.localizedDescription
                        + "\n\n" + String(localized: "The image has been removed from the list. The file itself was not changed."))
    }

    // MARK: - Closing

    /// Closes all open images and stops watching the folder and the background checks.
    /// Used to clean up after tests (so no warnings about missing images appear after the test folder is removed)
    func close() {
        stopSlideshow(exitsFullScreen: false)
        folderWatcher?.cancel()
        folderWatcher = nil
        watchedFolder = nil
        watchedFolderFD = nil
        refreshWork?.cancel()
        refreshWork = nil
        rereadFollowsRewatch = false
        validationGeneration += 1   // Discard the results of background checks in progress
        openGeneration += 1         // Discard the listing of an opened image's folder in progress
        isListingOpenedFolder = false
        refreshSkippedWhileListing = false
        files = []
        compareSelection = []
        modificationDates = [:]
        index = nil
    }

    // MARK: - Sharing

    /// Identifies a file for sharing (the image, the number of turns, the modification date and the file identifier,
    /// which tells apart a file that replaced another under the same name with the same date)
    private struct ShareKey: Hashable {
        let url: URL
        let quarterTurns: Int
        let modified: Date?
        let identity: UInt64?
    }

    /// Files for sharing, made in the rotated orientation
    @Published private var shareFiles: [ShareKey: URL] = [:]
    /// The original file's version when each copy in shareFiles was made (nil if it couldn't be read)
    private var shareFileSources: [ShareKey: SourceVersion?] = [:]
    /// Kept copies offered again whose original is being checked (see checkReusedShareFile), each with whether it was
    /// offered again once more during the check (the check may have read the original before it was rewritten)
    private var checkingShareFiles: [URL: Bool] = [:]

    /// What tells one content of a file from another when its modification date and inode didn't change (it was
    /// rewritten in place and its date set back): the status change time, which can't be set back, and the size
    private struct SourceVersion: Equatable, Sendable {
        let changed: timespec
        let size: Int64

        static func == (a: Self, b: Self) -> Bool {
            a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec && a.size == b.size
        }

        /// The file's version (following a symbolic link), or nil if it can't be read
        static func of(_ url: URL) -> SourceVersion? {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            return SourceVersion(changed: info.st_ctimespec, size: Int64(info.st_size))
        }
    }
    /// Files for sharing being made (so the same one isn't made twice)
    private var preparingShareFiles: Set<ShareKey> = []
    /// The work that makes a file for sharing after a short wait (cancelled by the next rotation in a row)
    private var shareWork: DispatchWorkItem?
    /// The wait after rotating before making the file for sharing (seconds)
    private static let shareDelay: TimeInterval = 0.4
    /// How long a copy for sharing is kept after it stops being the current image's (seconds).
    /// It may still be in use: AirDrop reads it only once the other side accepts, and that can be after moving to
    /// another image. Whatever is left is removed at the next launch. Tests shorten it
    var staleShareFileLifetime: TimeInterval = 600
    /// How many copies no longer current are kept at most; past that, the oldest is removed early.
    /// Keeps the temporary folder from filling up when moving through many rotated images. Tests lower it
    var maxStaleShareFiles = 5
    /// Copies for sharing that are no longer current, oldest first, each with the work that removes it when its time
    /// is up. Coming back to the same image in the same orientation uses its copy again instead of making another
    /// A copy found out of date is no longer reusable, but stays on disk until its time is up (a share may still read it)
    private var staleShareFiles: [(key: ShareKey, file: URL, source: SourceVersion?, reusable: Bool,
                                   removal: DispatchWorkItem)] = []

    /// Removes files for sharing left by Arnuo processes no longer running (called at launch)
    nonisolated static func removeLeftoverShareFiles() {
        _ = shareRoot
    }

    /// The folder for files for sharing: this process's own (see ProcessTemporaryFolder), so another Arnuo launched
    /// meanwhile doesn't remove them. The folders of Arnuo processes no longer running are removed on first use (at launch)
    nonisolated private static let shareRoot: URL = ProcessTemporaryFolder.make(named: "ArnuoShare")

    /// Whether the image to print is being loaded (so pressing ⌘P again doesn't open a second print panel)
    private(set) var isPreparingPrint = false

    /// Whether removing stale files for sharing is waiting to run
    private var isShareCleanupScheduled = false

    private var currentShareKey: ShareKey? {
        guard let url = currentURL else { return nil }
        return ShareKey(url: url, quarterTurns: rotations[url] ?? 0, modified: modificationDates[url],
                        identity: fileIdentifiers[url])
    }

    /// The file to share (the toolbar's Share button).
    /// The original file if not rotated; a rotated copy when rotated on screen
    /// (nil while it's being made; the Share button can't be used then)
    var shareURL: URL? {
        // Don't share while comparing or editing (it's unclear which image to share)
        guard !isComparing, !isEditing, let key = currentShareKey else { return nil }
        if key.quarterTurns == 0 { return key.url }
        return shareFiles[key]
    }

    /// If the current image is rotated on screen, makes a rotated file for sharing in the background.
    /// Waits a little first, so nothing is made when rotating several times in a row or moving to another image right away.
    /// Removes the ones for other images (so they don't pile up in the temporary folder).
    /// Called when the list, the shown image, a rotation, a modification date or a file identifier changes
    func prepareShareFile() {
        // Remove stale copies once the current change is done: the list, the index and the rotations are updated
        // one after another, and in between the current image can look like another one (its copy would be removed)
        if !isShareCleanupScheduled {
            isShareCleanupScheduled = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.isShareCleanupScheduled = false
                    self?.removeStaleShareFiles()
                }
            }
        }
        shareWork?.cancel()
        shareWork = nil
        guard let key = currentShareKey, key.quarterTurns != 0,
              shareFiles[key] == nil, !preparingShareFiles.contains(key) else { return }
        // Back to an image whose copy is still kept: use it again right away if it's still on disk (checked here:
        // the copy is on this Mac). Whether the original was rewritten meanwhile (in place, keeping its date and
        // inode) is checked afterwards in the background: the original may be on a network volume that stopped
        // answering. A copy gone from disk is forgotten, and a new one is made
        if let i = staleShareFiles.firstIndex(where: { $0.key == key && $0.reusable }) {
            let file = staleShareFiles[i].file
            if FileManager.default.fileExists(atPath: file.path) {
                let kept = staleShareFiles.remove(at: i)
                kept.removal.cancel()
                shareFiles[key] = kept.file
                shareFileSources[key] = kept.source
                checkReusedShareFile(kept.file, for: key, source: kept.source)
                return
            }
            removeStaleShareFile(at: file)
        }
        // Runs on the main queue (passed to asyncAfter), so state that this runs on the main actor
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.currentShareKey == key else { return }
                self.makeShareFile(for: key)
            }
        }
        shareWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.shareDelay, execute: work)
    }

    /// Stops offering files for sharing other than the one for the current image (in its current orientation).
    /// They're kept on disk for staleShareFileLifetime, so a share still reading one isn't cut off, but no more than
    /// maxStaleShareFiles of them
    private func removeStaleShareFiles() {
        let current = currentShareKey
        let stale = shareFiles.filter { $0.key != current }
        guard !stale.isEmpty else { return }
        shareFiles = shareFiles.filter { $0.key == current }
        let sources = shareFileSources
        shareFileSources = shareFileSources.filter { $0.key == current }
        // Not entries that use the original file because a copy couldn't be made
        for (key, file) in stale where file != key.url {
            keepStaleShareFile(file, for: key, source: sources[key] ?? nil, reusable: true)
        }
    }

    /// Keeps a copy no longer offered on disk for staleShareFileLifetime (a share may still read it), removing the
    /// oldest kept copy past maxStaleShareFiles
    /// - Parameter reusable: Whether coming back to its image may offer it again (false once found out of date)
    private func keepStaleShareFile(_ file: URL, for key: ShareKey, source: SourceVersion?, reusable: Bool) {
        // Runs on the main queue (passed to asyncAfter), so state that this runs on the main actor
        let removal = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.removeStaleShareFile(at: file) }
        }
        staleShareFiles.append((key, file, source, reusable, removal))
        DispatchQueue.main.asyncAfter(deadline: .now() + staleShareFileLifetime, execute: removal)
        while staleShareFiles.count > maxStaleShareFiles, let oldest = staleShareFiles.first {
            removeStaleShareFile(at: oldest.file)
        }
    }

    /// Checks in the background that the original of a kept copy offered again wasn't rewritten meanwhile.
    /// If it was, stops offering the copy and makes a new one. The out-of-date copy stays on disk until its time is up
    /// (a share started in the meantime may be reading it)
    private func checkReusedShareFile(_ file: URL, for key: ShareKey, source: SourceVersion?) {
        // One check per copy: on a network volume that stopped answering, each check holds a thread until the request
        // times out, so coming back to the image again doesn't start another. It's noted instead, and the original
        // is checked again when the check is done
        guard checkingShareFiles[file] == nil else {
            checkingShareFiles[file] = true
            return
        }
        checkingShareFiles[file] = false
        Task { [weak self] in
            let unchanged = await Task.detached(priority: .medium) { SourceVersion.of(key.url) == source }.value
            guard let self else { return }
            let offeredAgain = self.checkingShareFiles.removeValue(forKey: file) ?? false
            guard !unchanged else {
                // Offered again during the check and still offered: check again (if it's no longer offered, the next
                // return to the image checks it)
                if offeredAgain, self.shareFiles[key] == file {
                    self.checkReusedShareFile(file, for: key, source: source)
                }
                return
            }
            if self.shareFiles[key] == file {
                // Still offered: stop offering it, keep it on disk, and make a new one
                self.shareFiles[key] = nil
                self.shareFileSources[key] = nil
                self.keepStaleShareFile(file, for: key, source: source, reusable: false)
                self.prepareShareFile()
            } else if let i = self.staleShareFiles.firstIndex(where: { $0.file == file }) {
                // Moved to another image meanwhile, so it's kept again: don't offer it again
                self.staleShareFiles[i].reusable = false
            }
        }
    }

    /// Removes a copy no longer current from disk. Found by its file: an out-of-date copy and the new one made in its
    /// place can both be kept for the same image
    private func removeStaleShareFile(at file: URL) {
        guard let i = staleShareFiles.firstIndex(where: { $0.file == file }) else { return }
        let kept = staleShareFiles.remove(at: i)
        kept.removal.cancel()
        try? FileManager.default.removeItem(at: kept.file.deletingLastPathComponent())
    }

    /// Makes the rotated file for sharing in the background
    private func makeShareFile(for key: ShareKey) {
        preparingShareFiles.insert(key)
        let folder = Self.shareRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        // Match the priority of ImageIO's internal work (to avoid priority inversion, as for image loading)
        Task { [weak self] in
            // If it couldn't be made, share the original file
            // The original's version is read before copying, so a rewrite during the copy makes it look out of date
            let (made, source) = await Task.detached(priority: .medium) {
                let source = SourceVersion.of(key.url)
                return (ViewerModel.makeShareCopy(of: key.url, quarterTurns: key.quarterTurns, in: folder) ?? key.url,
                        source)
            }.value
            guard let self else { return }
            self.preparingShareFiles.remove(key)
            // If it moved to another image or the rotation changed meanwhile, don't use it and remove it
            guard self.currentShareKey == key else {
                if made != key.url { try? FileManager.default.removeItem(at: folder) }
                return
            }
            self.shareFiles[key] = made
            self.shareFileSources[key] = source
        }
    }

    /// Makes the rotated copy to share in a folder of its own, and removes that folder if the copy fails
    /// (the original is shared instead, and nothing else would remove the folder until the next launch)
    /// (internal so tests can use it)
    nonisolated static func makeShareCopy(of url: URL, quarterTurns: Int, in folder: URL) -> URL? {
        if let copy = makeRotatedCopy(of: url, quarterTurns: quarterTurns, in: folder) { return copy }
        try? FileManager.default.removeItem(at: folder)
        return nil
    }

    /// Makes a rotated copy in folder.
    /// For JPEG, HEIC, HEIF and TIFF, only the orientation (EXIF) is rewritten and the image itself is untouched (no quality loss).
    /// Other formats (PNG, GIF, WebP, SVG and so on, whose orientation many apps ignore or can't hold) are written as
    /// a rotated PNG. The format is judged by the contents, and the copy is named for it
    /// - Parameter quarterTurns: How many times it was rotated right in Arnuo (1 to 3)
    nonisolated static func makeRotatedCopy(of url: URL, quarterTurns: Int, in folder: URL) -> URL? {
        let turns = normalizedTurns(quarterTurns)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil
        else { return nil }

        // ImageIO has no type for SVG: it goes to the PNG below, which reads it with NSImage
        let losslessTypes: [UTType] = [.jpeg, .heic, .heif, .tiff]
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let type = CGImageSourceGetType(source), let utType = UTType(type as String),
           losslessTypes.contains(where: { utType.conforms(to: $0) }) {
            let props = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any]
            let orientation = props?[kCGImagePropertyOrientation] as? Int ?? 1
            let destinationURL = folder.appendingPathComponent(copyName(of: url, type: utType))
            if let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL, type, 1, nil) {
                let options: [CFString: Any] = [
                    kCGImageDestinationOrientation: rotatedOrientation(orientation, quarterTurns: turns)
                ]
                if CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil) {
                    return destinationURL
                }
            }
        }

        // Write the rotated image as a PNG (named "original name.png")
        guard let rotated = decodedImage(at: url, quarterTurns: turns, maxPixel: nil),   // The EXIF orientation is applied too
              let data = encode(rotated, type: .png) else { return nil }
        let destinationURL = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("png")
        return (try? data.write(to: destinationURL)) != nil ? destinationURL : nil
    }

    /// The name of a copy written in the original's own format: the original name, or with the extension of what it
    /// holds when its extension says another format (a HEIC named .jpg), so apps that go by the name can open it
    nonisolated static func copyName(of url: URL, type: UTType) -> String {
        let named = UTType(filenameExtension: url.pathExtension)
        if let named, named.conforms(to: type) || type.conforms(to: named) { return url.lastPathComponent }
        guard let ext = type.preferredFilenameExtension else { return url.lastPathComponent }
        return url.deletingPathExtension().lastPathComponent + "." + ext
    }

    /// The EXIF orientation (1 to 8) after rotating right (clockwise) quarterTurns times
    nonisolated static func rotatedOrientation(_ orientation: Int, quarterTurns: Int) -> Int {
        // The orientation after one turn right (orientations that include a mirror stay mirrored as they rotate)
        let clockwise = [1: 6, 2: 7, 3: 8, 4: 5, 5: 2, 6: 3, 7: 4, 8: 1]
        var result = (1...8).contains(orientation) ? orientation : 1
        for _ in 0..<normalizedTurns(quarterTurns) {
            result = clockwise[result] ?? 1
        }
        return result
    }

    /// Rotates an image right (clockwise) in 90° steps
    nonisolated static func rotate(_ image: CGImage, quarterTurns: Int) -> CGImage? {
        let turns = normalizedTurns(quarterTurns)
        guard turns != 0 else { return image }
        let w = image.width, h = image.height
        let newWidth = turns % 2 == 0 ? w : h
        let newHeight = turns % 2 == 0 ? h : w
        // Use the original image's color space (sRGB if it isn't RGB)
        guard let context = image.makeBitmapContext(width: newWidth, height: newHeight) else { return nil }
        context.interpolationQuality = .none   // In 90° steps, so the pixels are just moved
        // Rotate around the center (CGContext's y points up, so clockwise is a negative angle)
        context.translateBy(x: CGFloat(newWidth) / 2, y: CGFloat(newHeight) / 2)
        context.rotate(by: -CGFloat(turns) * .pi / 2)
        context.draw(image, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2,
                                       width: CGFloat(w), height: CGFloat(h)))
        return context.makeImage()
    }

    // MARK: - Slideshow

    /// Enters or exits full screen (the button at the trailing end of the bottom toolbar)
    func toggleFullScreen() {
        viewerWindow?.toggleFullScreen(nil)
    }

    /// The Slideshow button: entering full screen when starting, and exiting full screen when stopping
    /// (leaving full screen also ends the slideshow)
    func toggleSlideshow() {
        // Don't start while comparing (stopping is always possible)
        if isComparing || isEditing, !isSlideshowRunning { return }
        if isSlideshowRunning {
            stopSlideshow()   // Also returns from full screen to the window
            return
        }
        guard !isSlideshowStarting else { return }
        // If zoomed in, first return to fit to window (a 0.25-second animation), then start the slideshow
        if let canvas, !canvas.isFittedToWindow {
            isSlideshowStarting = true
            canvas.resetZoom(byUser: false)
            slideshowStartTimer?.invalidate()
            let timer = makeMainTimer(interval: 0.3, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.slideshowStartTimer = nil
                // Not if it was stopped meanwhile (Esc, another image was opened, or a panel or sheet was asked for)
                guard self.isSlideshowStarting else { return }
                self.isSlideshowStarting = false
                // Nor behind a sheet or an app-modal panel still shown: the start is dropped, so the button works
                // again afterwards
                guard !self.isSheetShown, NSApp.modalWindow == nil else { return }
                self.beginSlideshowInFullScreen()
            }
            // Not while a menu is open (event tracking), so an item chosen from a menu opened during the wait calls
            // the start off before it fires. It does fire in an app-modal panel's or alert's loop (such as a failed
            // save's alert), where the modalWindow check drops the start, rather than once the alert is dismissed
            RunLoop.main.add(timer, forMode: .default)
            RunLoop.main.add(timer, forMode: .modalPanel)
            slideshowStartTimer = timer
        } else {
            beginSlideshowInFullScreen()
        }
    }

    /// true while returning from zoom (just before the slideshow starts), so pressing the button again doesn't start it twice
    /// (internal so the key handler can cancel it with Esc)
    var isSlideshowStarting = false

    /// The wait for the zoom to return before the slideshow starts (replaced if the button is pressed again after
    /// a start was called off, so an earlier wait can't start it before the zoom has returned)
    private var slideshowStartTimer: Timer?

    /// Calls off a slideshow waiting for the zoom to return, when a panel or a sheet is asked for (Save As, Open…,
    /// Open With › Other…, Resize Image, Move to Trash, Recognize Text). Done when it's asked for, not judged when the
    /// wait ends, so it doesn't depend on whether the panel's modal session or the sheet has begun by then
    func callOffSlideshowStart() {
        isSlideshowStarting = false
    }

    private func beginSlideshowInFullScreen() {
        startSlideshow()
        if isSlideshowRunning, let window = viewerWindow, !window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
    }

    /// The duration of the slideshow's crossfade (seconds)
    private static let slideshowFadeDuration: TimeInterval = 0.5

    func startSlideshow() {
        guard files.count > 1, !isComparing, !isEditing else { return }
        isSlideshowRunning = true
        restartSlideshowTimer()
    }

    /// Stops the slideshow. Stopping a running slideshow also exits full screen, whether it's stopped
    /// with the button or automatically (e.g. only one image left, or a warning about a missing image)
    /// - Parameter exitsFullScreen: false when full screen is already being exited, or is exited by the caller
    func stopSlideshow(exitsFullScreen: Bool = true) {
        let wasRunning = isSlideshowRunning
        isSlideshowStarting = false   // Also cancels a slideshow about to start (after returning from zoom)
        slideshowTimer?.invalidate()
        slideshowTimer = nil
        slideshowWaitsForImage = false
        isSlideshowRunning = false
        if exitsFullScreen, wasRunning, let window = viewerWindow, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
    }

    private func restartSlideshowTimer() {
        slideshowWaitsForImage = false
        guard isSlideshowRunning else { return }
        slideshowTimer?.invalidate()
        let timer = makeMainTimer(interval: slideshowInterval, repeats: true) { [weak self] _ in
            self?.slideshowTick()
        }
        RunLoop.main.add(timer, forMode: .common)   // Keep it running while menus are open and so on
        slideshowTimer = timer
    }

    /// The slideshow's time for the next image. If the image moved to last time hasn't appeared yet (a slow volume, or
    /// a large file), it waits for it: moving on would start a new load that throws that one away, so the screen would
    /// stay on one image while the slideshow went through the folder behind it. (internal so tests can call it)
    func slideshowTick() {
        guard isSlideshowRunning, let current = index, !files.isEmpty else { return }
        if canvas?.isLoadingImage == true {
            slideshowWaitsForImage = true
            return
        }
        // Only the slideshow returns to the first image after the last and repeats
        lastStepDirection = 1
        // The slideshow always switches with a crossfade, whatever the setting (slower, for viewing photos)
        canvas?.prepareSlide(direction: 1, style: .crossfade, duration: Self.slideshowFadeDuration)
        // The image's time is counted from when it appears, not from this tick: one that takes most of the interval
        // to load would otherwise be shown only for what's left of it
        slideshowWaitsForImage = true
        index = (current + 1) % files.count
    }

    /// true from the slideshow moving to an image until it appears (also while a tick waits for it)
    private(set) var slideshowWaitsForImage = false

    /// The canvas showed a newly loaded image. If it's the one the slideshow moved to, the image gets its full
    /// interval from now on
    func slideshowImageDidAppear() {
        guard slideshowWaitsForImage else { return }
        restartSlideshowTimer()
    }

    /// When the interval changes in Settings, apply it to the running slideshow right away
    func slideshowIntervalDidChange() {
        restartSlideshowTimer()
    }

    // MARK: - Printing

    /// Prints the current image, with its on-screen rotation, scaled down to fit the paper
    func printCurrent() {
        // Don't print while comparing (it's unclear which image to print), nor during a slideshow (it would move on
        // while the image is prepared, and the print panel would never appear), also while one is about to start
        guard canExport, !isSlideshowStarting, !isPreparingPrint, !isSheetShown, let url = currentURL else { return }
        let modified = modificationDates[url]
        isPreparingPrint = true
        Task { [weak self] in
            // Load it the same way as for display (with the EXIF orientation applied), in the background
            // so RAW and huge images don't hold up the app. Capped like Copy Image, so it doesn't use a lot of memory
            let decoded = await Task.detached(priority: .userInitiated) {
                CanvasView.decodeImage(at: url, maxPixel: 8192)
            }.value
            guard let self else { return }
            self.isPreparingPrint = false
            // If the image changed meanwhile (moved to another image, started editing, comparing or a slideshow),
            // don't print
            guard let source = decoded?.image, self.canExport, !self.isSlideshowStarting, self.currentURL == url,
                  self.modificationDates[url] == modified else { return }
            self.runPrint(source, url: url)
        }
    }

    /// Shows the print panel for the loaded image, with the current on-screen rotation
    private func runPrint(_ source: NSImage, url: URL) {
        let image = Self.rotated(source, quarterTurns: currentRotation)

        let view = NSImageView(frame: NSRect(origin: .zero, size: image.size))
        view.image = image
        view.imageScaling = .scaleProportionallyUpOrDown

        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        info.orientation = image.size.width > image.size.height ? .landscape : .portrait

        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = url.lastPathComponent
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        if let window = alertWindow {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }

    /// Makes an image rotated in 90° steps (1 = 90° to the right)
    private static func rotated(_ image: NSImage, quarterTurns: Int) -> NSImage {
        let turns = normalizedTurns(quarterTurns)
        guard turns != 0 else { return image }
        let size = image.size
        let newSize = turns % 2 == 0 ? size : NSSize(width: size.height, height: size.width)
        return NSImage(size: newSize, flipped: false) { _ in
            let transform = NSAffineTransform()
            transform.translateX(by: newSize.width / 2, yBy: newSize.height / 2)
            transform.rotate(byDegrees: -CGFloat(turns) * 90)   // In AppKit, negative angles are clockwise
            transform.concat()
            image.draw(in: NSRect(x: -size.width / 2, y: -size.height / 2,
                                  width: size.width, height: size.height))
            return true
        }
    }

    // MARK: - Rotation (display only)

    var currentRotation: Int {
        guard let url = currentURL else { return 0 }
        return rotations[url] ?? 0
    }

    func rotateLeft() { rotate(by: -1) }
    func rotateRight() { rotate(by: 1) }

    private func rotate(by delta: Int) {
        guard showsSingleImage, let url = currentURL else { return }
        rotations[url] = normalizedTurns((rotations[url] ?? 0) + delta)
    }

    // MARK: - Zoom (delegated to the canvas)

    /// The zoom factor per step with the keyboard or buttons
    private static let zoomStep: CGFloat = 1.15
    func zoomIn() { canvas?.zoom(by: Self.zoomStep) }
    func zoomOut() { canvas?.zoom(by: 1 / Self.zoomStep) }
    func resetZoom() { canvas?.resetZoom() }
    func actualSize() { canvas?.actualSize() }

    /// The Actual Size button: when fitted to the window, switches to actual size (1:1);
    /// otherwise (zoomed in or out), switches to fit to window
    func toggleActualSize() {
        guard let canvas else { return }
        if canvas.isFittedToWindow {
            canvas.actualSize()
        } else {
            canvas.resetZoom()
        }
    }

    /// Sets the scale from the slider (at once, following the knob) or the zoom menu (animated)
    /// - Parameter animated: Whether to zoom smoothly. Then the shown scale follows the animation as it runs,
    ///   rather than jumping to the chosen one first
    func setZoomScale(_ scale: CGFloat, animated: Bool = false) {
        if !animated { zoom.scale = scale }
        canvas?.setScale(scale, animated: animated)
    }

    /// Scale notifications from the canvas (may be called while drawing, so applied in the next run loop pass)
    func updateZoomState(scale: CGFloat, minScale: CGFloat, maxScale: CGFloat) {
        DispatchQueue.main.async { [weak self] in
            self?.zoom.update(scale: scale, minScale: minScale, maxScale: maxScale)
        }
    }

    /// Panning with the arrow keys
    @discardableResult
    func pan(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let canvas else { return false }
        canvas.pan(dx: dx, dy: dy)
        return true
    }

    // MARK: - Exif popover

    /// Whether the Exif popover is open (key handling changes while it's open)
    var isExifShown = false
    /// Asks the bottom toolbar to close the Exif popover (it closes when the value changes)
    @Published var exifCloseRequest = 0

    /// Lets the bottom toolbar report that the Exif popover opened or closed
    func exifShownChanged(_ shown: Bool) {
        isExifShown = shown
    }

    /// Closes the Exif popover if it's open
    func closeExif() {
        if isExifShown { exifCloseRequest += 1 }
    }

}
