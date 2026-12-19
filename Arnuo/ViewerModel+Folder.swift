import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Folder handling: listing the folder, watching and rereading it, tracking renamed files, checking contents,
// and removing missing or unreadable images from the list
extension ViewerModel {
    // MARK: - Folder listing

    /// The supported images in a folder (by name). nil if the folder can't be read
    /// (internal so tests can use it)
    nonisolated static func imageFiles(in folder: URL, includingLinks links: Set<String> = []) -> [URL]? {
        listFolder(folder, includingLinks: links)?.files
    }

    /// The supported images in a folder (by name) and their modification dates. nil if the folder can't be read.
    /// Everything needed is read together while listing, rather than querying each file again
    /// (so it's fast even for folders with many images or on a network)
    /// - Parameter links: The names of symbolic links to list (images opened through them). Other links aren't listed:
    ///   checking where they point would reach their targets' disks, which can stall on a sleeping or offline network disk
    nonisolated static func listFolder(_ folder: URL, includingLinks links: Set<String> = []) -> FolderListing? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey, .contentModificationDateKey,
                                      .fileIdentifierKey, .isSymbolicLinkKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return nil }
        let keySet = Set(keys)
        var entries: [(url: URL, name: String)] = []
        var dates: [URL: Date] = [:]
        var identifiers: [URL: UInt64] = [:]
        // The listed URLs are made again from their paths. The ones the folder listing returns are backed by NSURL,
        // and comparing or hashing those (done for every image whenever the folder changes) takes several times longer.
        // The folder's path is taken from the returned URLs, which have symbolic links resolved (/private/var, not /var),
        // so the listed URLs stay in the same form as before
        let folderPath = urls.first?.deletingLastPathComponent().path ?? folder.path
        entries.reserveCapacity(urls.count)
        dates.reserveCapacity(urls.count)
        identifiers.reserveCapacity(urls.count)
        for url in urls where supportedExtensions.contains(url.pathExtension.lowercased()) {
            guard var values = try? url.resourceValues(forKeys: keySet) else { continue }
            // The file identifier is the listed file's own (for a symbolic link, the link's, so it's a separate image,
            // combined with its target's below)
            var identifier = values.fileIdentifier
            // A symbolic link is listed only when an image was opened through it, and it points to an image file
            // (so the opened image stays listed). Whether it's a file, and its modification date, are the target's
            if values.isSymbolicLink == true {
                let name = url.lastPathComponent
                guard links.contains(where: { $0.compare(name, options: .caseInsensitive) == .orderedSame }),
                      let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: keySet),
                      target.isSymbolicLink != true else { continue }
                values = target
                identifier = identifier.map { linkIdentifier(link: $0, target: target.fileIdentifier) }
            }
            guard // Don't include folders with names like "photos.png" (only files)
                  values.isRegularFile == true,
                  // Don't list files that aren't on the Mac, such as in iCloud Drive
                  values.ubiquitousItemDownloadingStatus != .notDownloaded else { continue }
            let name = url.lastPathComponent
            let listed = URL(fileURLWithPath: (folderPath as NSString).appendingPathComponent(name), isDirectory: false)
            entries.append((listed, name))
            if let date = values.contentModificationDate { dates[listed] = date }
            if let identifier { identifiers[listed] = identifier }
        }
        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return FolderListing(files: entries.map(\.url), dates: dates, identifiers: identifiers)
    }

    /// Files that left their old name and appeared under another with the same file identifier (renamed).
    /// A name also counts as left and appeared when another file took it: renamed over an existing file
    /// (the old name is then gone, or holds another file), or two files whose names were swapped.
    /// A file saved anew under a name (also keeping the old one as a backup) isn't a rename. Judged by FileTracker.
    /// Returns a map from the old URL to the new URL
    nonisolated static func renamedFiles(from old: [URL], identifiers oldIdentifiers: [URL: UInt64],
                                         to new: [URL], identifiers newIdentifiers: [URL: UInt64]) -> [URL: URL] {
        let tracker = FileTracker(from: ListedFiles(files: old, identifiers: oldIdentifiers),
                                  to: ListedFiles(files: new, identifiers: newIdentifiers))
        guard tracker.hasArrivals else { return [:] }
        var renamed: [URL: URL] = [:]
        for url in old {
            if let location = tracker.location(of: url), location != url { renamed[url] = location }
        }
        return renamed
    }


    // MARK: - Watching and rereading the folder, and missing images

    /// When the folder's contents change (added, deleted, moved, renamed and so on), updates the list without warning
    /// - Parameter opened: The folder already opened (O_EVTONLY) off the main actor, if it was (see refreshFolder).
    ///   It's then owned by the watcher, and closed with it
    func watchFolder(_ folder: URL, opened: Int32? = nil) {
        folderWatcher?.cancel()
        folderWatcher = nil
        watchedFolder = folder
        watchedFolderFD = nil
        let fd = opened ?? Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedFolderFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            // revoke is sent when the disk holding the folder is ejected
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .revoke], queue: .main)
        // Watcher events arrive on the main queue (queue: .main), so state that this runs on the main actor
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleRefresh() } }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        folderWatcher = source
    }

    /// Whether the watcher still watches this folder. false after the folder's disk was ejected (and inserted again),
    /// or after the folder was deleted and made again: the watcher then points to a folder that's gone
    func isWatchingFolder(_ folder: URL) -> Bool {
        guard let source = folderWatcher, !source.isCancelled, let fd = watchedFolderFD else { return false }
        return Self.isFolder(folder, openAs: fd)
    }

    /// Whether the folder at this path is the one open as fd. Reads the file system only, so it can run off the main
    /// actor (on a network volume, it can wait on the server)
    nonisolated static func isFolder(_ folder: URL, openAs fd: Int32) -> Bool {
        isItem(atPath: folder.path, openAs: fd)
    }

    /// Whether the file or folder at this path is the one open as fd (the same device and inode), not another
    /// that took its name
    nonisolated static func isItem(atPath path: String, openAs fd: Int32) -> Bool {
        var opened = stat(), current = stat()
        guard fstat(fd, &opened) == 0, stat(path, &current) == 0 else { return false }
        return opened.st_dev == current.st_dev && opened.st_ino == current.st_ino
    }

    /// The new location of the watched folder if it was renamed or moved. nil if it hasn't changed.
    /// Moving it to the Trash is treated like a deletion (nil)
    func movedFolderLocation() -> URL? {
        guard let fd = watchedFolderFD, let old = watchedFolder else { return nil }
        return Self.movedLocation(of: old, fd: fd)
    }

    /// Where the folder open as fd is now, if not at old (it was renamed or moved). Reads the file system only, so
    /// it can run off the main actor (on a network volume, it can wait on the server)
    nonisolated static func movedLocation(of old: URL, fd: Int32) -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return nil }
        // Read up to the terminating 0 as a UTF-8 string
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let path = String(decoding: bytes, as: UTF8.self)
        guard !path.isEmpty, !isInTrash(URL(fileURLWithPath: path)) else { return nil }
        let moved = URL(fileURLWithPath: path, isDirectory: true)
        guard moved.resolvingSymlinksInPath().path != old.resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: moved.path) else { return nil }
        return moved
    }

    /// Whether the location is inside a Trash: the home folder's (.Trash) or an external disk's (.Trashes)
    nonisolated static func isInTrash(_ url: URL) -> Bool {
        let components = url.standardizedFileURL.pathComponents
        return components.contains(".Trash") || components.contains(".Trashes")
    }

    /// Updates the URLs of the listed images and each image's records (rotation, modification date and so on) to the folder's new location.
    /// The shown image and its rotation are kept
    func relocateFolder(to folder: URL) {
        // List the new location in the background, so the screen doesn't freeze on network folders
        guard !isRelocatingFolder else { return }
        isRelocatingFolder = true
        let old = watchedFolder
        Task { [weak self] in
            let links = self?.listedLinkNames ?? []
            let listed = await Task.detached(priority: .userInitiated) {
                ViewerModel.imageFiles(in: folder, includingLinks: links)
            }.value
            guard let self else { return }
            self.isRelocatingFolder = false
            // If another folder was opened meanwhile, don't switch. Reread that one instead: its changes were skipped
            // while this was being listed (refreshFolder waits for the move)
            guard self.watchedFolder == old else {
                if self.watchedFolder != nil { self.scheduleRefresh() }
                return
            }
            self.relocateFolder(to: folder, listed: listed ?? [])
            // Reread the new location (the watcher's events during the move may have been skipped)
            self.refreshFolder()
        }
    }

    /// Switches to the new location using the URLs listed there
    /// (so they're treated as the same images when the list is reread later)
    private func relocateFolder(to folder: URL, listed: [URL]) {
        var byName: [String: URL] = [:]
        for url in listed { byName[url.lastPathComponent] = url }
        func moved(_ url: URL) -> URL {
            // (isDirectory given, so the URL is made without asking the disk whether it's a folder)
            byName[url.lastPathComponent] ?? folder.appendingPathComponent(url.lastPathComponent, isDirectory: false)
        }
        func movedKeys<Value>(_ dictionary: [URL: Value]) -> [URL: Value] { dictionary.compactMapKeys(moved) }
        watchedFolder = folder
        modificationDates = movedKeys(modificationDates)
        // Only this folder's images move with it (rotations of images in folders opened before are dropped,
        // so they don't land on images of the same name here)
        let listedFiles = Set(files)
        rotations = movedKeys(rotations.filter { listedFiles.contains($0.key) })
        rejectedFiles = movedKeys(rejectedFiles)
        validatedFiles = movedKeys(validatedFiles)
        fileIdentifiers = movedKeys(fileIdentifiers)
        restoredImage = restoredImage.map(moved)
        moveCompareIDs(moved)
        compareSelection = compareSelection.map(moved)
        files = files.map(moved)   // The order doesn't change, so index stays as it is
        // A check under way reads the old locations, which are gone: what it hadn't reached would never be checked
        validateFilesInBackground()
    }

    /// Ignores a reread that's under way and rereads afresh. For when the list was changed after the reread may have
    /// listed the folder (e.g. an image moved to the Trash), so it doesn't put back what was removed
    func discardPendingReread() {
        refreshGeneration += 1
        if watchedFolder != nil { scheduleRefresh() }
    }

    /// Change notifications keep coming while copying and so on, so reread once things settle
    func scheduleRefresh() {
        refreshWork?.cancel()
        // Runs on the main queue (passed to asyncAfter), so state that this runs on the main actor
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refreshFolder() } }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }


    /// Rereads the folder and updates the list, keeping the shown image selected.
    /// The list is made in the background, so the screen doesn't freeze for folders with many images or on a network
    /// Also called each time Arnuo becomes the active app, so on a network volume (see `checksFilesInBackground`)
    /// nothing here reads the file system on the main actor: a server that stopped answering would freeze the window
    func refreshFolder() {
        // If the folder was renamed or moved elsewhere, switch to the new location. On a network volume that's
        // looked up in the background, before listing the folder
        if !checksFilesInBackground, let moved = movedFolderLocation() {
            relocateFolder(to: moved)   // Rereads once it's switched
            return
        }
        guard let folder = watchedFolder, !isRelocatingFolder else { return }
        // While the opened image's folder is being listed, reread once that's done
        guard !isListingOpenedFolder else {
            refreshSkippedWhileListing = true
            return
        }
        refreshGeneration += 1
        let generation = refreshGeneration
        let list = listsFolderForReread
        let looksUpMove = checksFilesInBackground
        // The watcher's descriptor is only read while the watcher is unchanged: it's closed only after the watcher is
        // cancelled, which replaces it (and changes folderWatchGeneration), so the result is used only if that's unchanged
        let fd = folderWatcher?.isCancelled == false ? watchedFolderFD : nil
        let watch = folderWatchGeneration
        // A reread that follows starting the watcher again doesn't start it again (see below)
        let followsRewatch = rereadFollowsRewatch
        rereadFollowsRewatch = false
        Task { [weak self] in
            let links = self?.listedLinkNames ?? []
            let (moved, listing, isWatching, opened) = await Task.detached(priority: .userInitiated) {
                () -> (URL?, FolderListing?, Bool?, Int32?) in
                if looksUpMove, let fd, let moved = ViewerModel.movedLocation(of: folder, fd: fd) {
                    return (moved, nil, nil, nil)
                }
                let listing = list(folder, links)
                // Whether the watcher still watches this folder, read only when it could be listed. After its disk
                // was ejected and inserted again, or it was deleted and made again, the watcher points to the folder
                // that's gone and no longer reports changes (nil: not read, or not known)
                guard listing != nil else { return (nil, listing, nil, nil) }
                // Not watched: the folder is opened here to watch it, as opening it can wait on a server too.
                // Not for a reread that won't start the watcher again (below)
                let open = { followsRewatch ? nil : Darwin.open(folder.path, O_EVTONLY) }
                guard let fd else { return (nil, listing, false, open()) }   // Nothing watches it
                if ViewerModel.isFolder(folder, openAs: fd) { return (nil, listing, true, nil) }
                // The watched folder may have been renamed or moved after it was listed: follow it. Its descriptor
                // is the only way to find where it went, so the watcher isn't replaced then
                if let moved = ViewerModel.movedLocation(of: folder, fd: fd) { return (moved, nil, nil, nil) }
                // Another folder is at this path now (the disk inserted again, or the folder made again): watch that.
                // If nothing is there (e.g. just moved to the Trash), leave the watcher as it is
                var current = stat()
                guard stat(folder.path, &current) == 0 else { return (nil, listing, nil, nil) }
                return (nil, listing, false, open())
            }.value
            // Closed unless the watcher takes it
            var unused = opened
            defer { if let unused, unused >= 0 { Darwin.close(unused) } }
            guard let self, generation == self.refreshGeneration else { return }
            // If the watched folder was switched while reading, read again in the new location
            guard self.watchedFolder == folder else {
                if self.watchedFolder != nil { self.scheduleRefresh() }
                return
            }
            if let moved {
                // Not if the watcher was replaced meanwhile: the move was found through the earlier one
                if self.folderWatchGeneration == watch {
                    self.relocateFolder(to: moved)   // Rereads once it's switched
                } else {
                    self.scheduleRefresh()
                }
                return
            }
            self.applyFolderListing(listing)
            // An image put back from the Trash is shown once it's listed (not if the folder couldn't be listed:
            // a later reread may list it)
            if listing != nil { self.showRestoredImage() }
            // Watch the folder there now, and reread it once more: what changed after it was listed and before the
            // watcher started wasn't seen. That reread doesn't start the watcher again even if it still doesn't
            // match (rereading wouldn't stop); later rereads (a change, or coming back to Arnuo) may
            guard isWatching == false, !followsRewatch, self.folderWatchGeneration == watch else { return }
            self.watchFolder(folder, opened: opened)
            unused = nil
            self.rereadFollowsRewatch = true
            self.scheduleRefresh()
        }
    }

    /// Lets back into the list the removed images the listing shows changed: images removed from the list don't come
    /// back, except those overwritten with a new modification date, or replaced by another file with the same date
    /// (e.g. the original restored from a backup). Called wherever a listing replaces `fileIdentifiers` (a reread, and
    /// opening an image), since the replacement is told by comparing the listed identifier with the one recorded:
    /// once overwritten, a later reread would see none (the removed file's identifier stays in fileIdentifiers, since
    /// the listing has every file)
    func releaseRejectedFiles(changedIn listing: FolderListing) {
        for (url, date) in rejectedFiles {
            if listing.dates[url] != date {
                rejectedFiles[url] = nil
            } else if let old = fileIdentifiers[url], let new = listing.identifiers[url], new != old {
                rejectedFiles[url] = nil
            }
        }
    }

    /// Applies the reread folder listing
    func applyFolderListing(_ listing: FolderListing?) {
        guard let listing else {
            // If the folder itself can't be read because it's gone (e.g. its disk was ejected), remove only the missing images
            removeMissingFiles()
            return
        }
        let listed = listing.files
        let allDates = listing.dates
        releaseRejectedFiles(changedIn: listing)
        // (each step below goes through every image, so skip what isn't needed: it runs on every change in the folder)
        let list = rejectedFiles.isEmpty ? listed : listed.filter { rejectedFiles[$0] == nil }
        let dates = rejectedFiles.isEmpty ? allDates : allDates.filter { rejectedFiles[$0.key] == nil }
        let isListChanged = list != files
        // Treat renamed files as the same images (keeping the shown image, the compared images and the rotation).
        // A renamed file leaves the old list and joins the new one, or (renamed over another file, or names swapped)
        // the list stays the same but the names hold other files
        let identifiersChanged = listing.identifiers != fileIdentifiers
        let renamed = isListChanged || identifiersChanged
            ? Self.renamedFiles(from: files, identifiers: fileIdentifiers, to: list, identifiers: listing.identifiers)
            : [:]
        guard isListChanged || dates != modificationDates || !renamed.isEmpty else {
            // Only file identifiers changed. Either a name now holds another file with the same date (e.g. a copy
            // that kept the old file's date replaced it, or its identifier wasn't known before), or a file left out
            // of the list is gone (e.g. moved to the Trash), which needs nothing more
            let replaced = identifiersChanged
                && listing.identifiers.contains { url, new in fileIdentifiers[url] != new }
            // fileIdentifiers isn't published, so tell the views, which show images by it
            if replaced { objectWillChange.send() }
            fileIdentifiers = listing.identifiers
            if replaced {
                // A rotated copy for sharing was made from the file that was replaced: make it again
                prepareShareFile()
                // The new file hasn't been checked (its check was for the file it replaced): check it like a new file
                validateFilesInBackground()
            }
            return
        }
        fileIdentifiers = listing.identifiers
        modificationDates = dates
        // When the list changes (including overwrites), check the new files' contents in the background
        defer { validateFilesInBackground() }
        // If only overwritten and the order hasn't changed, stop here (thumbnails are remade when the modification date changes)
        guard isListChanged || !renamed.isEmpty else { return }

        func renamedURL(_ url: URL) -> URL { renamed[url] ?? url }
        // For what belongs to each image (rotation and so on): moved with a renamed file. What belonged to a file
        // another one was renamed over is dropped (that file is gone)
        let renameTargets = Set(renamed.values)
        func renamedOrDropped(_ url: URL) -> URL? {
            if let newURL = renamed[url] { return newURL }
            return renameTargets.contains(url) ? nil : url
        }
        func renamedKeys<Value>(_ dictionary: [URL: Value]) -> [URL: Value] { dictionary.compactMapKeys(renamedOrDropped) }
        let oldIndex = index
        let wasComparing = isComparing
        if !renamed.isEmpty {
            // Update them before replacing the list (images not in the list drop out of the comparison)
            moveCompareIDs(renamedOrDropped)
            compareSelection = compareSelection.compactMap(renamedOrDropped)
            rotations = renamedKeys(rotations)
            validatedFiles = renamedKeys(validatedFiles)
        }
        // If only one compared image is left, end the comparison and show it
        let current = lastComparedImage(remainingIn: list, wasComparing: wasComparing) ?? currentURL.map(renamedURL)
        // A compared image another was renamed over dropped out: with one left, the comparison ends
        if compareSelection.count == 1 { compareSelection = [] }
        let oldFiles = files
        files = list
        let remaining = Set(list)
        if !rotations.isEmpty {
            rotations = rotations.filter { remaining.contains($0.key) }
        }
        // Checks of files that are gone are dropped too
        validatedFiles = validatedFiles.filter { remaining.contains($0.key) }
        if files.count < 2 { stopSlideshow() }
        if list.isEmpty {
            index = nil
            showThumbnails = false
        } else if let current, let i = list.firstIndex(of: current) {
            index = i
        } else if let oldIndex {
            // If the shown image is gone, show the first image after it that's still listed (or the last one).
            // Going by position alone would skip images when several before it disappear or are added at once
            let next = oldFiles.dropFirst(oldIndex + 1).map(renamedURL).first(where: remaining.contains)
            index = next.flatMap { list.firstIndex(of: $0) } ?? list.count - 1
        } else {
            index = 0
        }
    }

    /// Records that another file now holds a listed image's name, found before the folder reread (which waits for
    /// changes to settle), e.g. when Move to Trash is confirmed. The image is shown, checked and shared anew, as the
    /// reread would do
    func noteReplacedFile(_ url: URL, identifier: UInt64) {
        guard files.contains(url), fileIdentifiers[url] != identifier else { return }
        // The file now there is another listed image (names swapped, or one renamed over the other): leave the
        // identifiers to the reread, which follows the rename. Recording it here would lose the image's own
        // identifier, so the reread couldn't tell where that image went
        guard !fileIdentifiers.contains(where: { $0.key != url && $0.value == identifier }) else { return }
        // fileIdentifiers isn't published, so tell the views, which show images by it
        objectWillChange.send()
        fileIdentifiers[url] = identifier
        prepareShareFile()
        validateFilesInBackground()
    }

    /// Removes the listed images that no longer exist, all at once. Used when the folder itself can't be read.
    /// Removing them one by one would move the shown image to each missing neighbor in turn and try to load it.
    /// The files are checked in the background: on a disconnected network folder, each check can wait a long time
    func removeMissingFiles() {
        let listed = files
        let generation = refreshGeneration
        let folder = watchedFolder
        // The watcher's descriptor, read only while the watcher is unchanged (see refreshFolder)
        let fd = folderWatcher?.isCancelled == false ? watchedFolderFD : nil
        let watch = folderWatchGeneration
        Task { [weak self] in
            let (missing, moved) = await Task.detached(priority: .userInitiated) { () -> ([URL], URL?) in
                let missing = listed.filter { !FileManager.default.fileExists(atPath: $0.path) }
                // The folder may have been renamed or moved rather than removed (e.g. just after a reread checked it
                // and before it listed it). Looked up here too, so a file server isn't asked on the main actor
                guard !missing.isEmpty, let folder, let fd else { return (missing, nil) }
                return (missing, ViewerModel.movedLocation(of: folder, fd: fd))
            }.value
            // Not if the folder was reread, another folder was opened or the watcher was replaced meanwhile
            // (the result may be out of date)
            guard let self, generation == self.refreshGeneration, self.watchedFolder == folder,
                  self.folderWatchGeneration == watch else { return }
            // Follow a moved folder instead of emptying the list (relocateFolder does nothing if under way)
            if let moved {
                self.relocateFolder(to: moved)
                return
            }
            self.removeFromList(missing)
        }
    }

    /// Checks the image to show. If the file is gone or can't be read, warns and removes it from the list
    /// Not while editing: the original is kept open for editing, so it's checked when editing ends.
    /// On a network volume the file is looked up in the background (see `checksFilesInBackground`)
    func checkCurrentFile() {
        guard !isEditing, let url = currentURL else { return }
        let lookup = CurrentFileLookup(url: url, watchedFolder: watchedFolder, watchedFolderFD: watchedFolderFD)
        guard checksFilesInBackground else {
            checkCurrentFile(url, state: looksUpCurrentFile(lookup))
            return
        }
        // One lookup at a time. A check asked for meanwhile is noted, and the image shown then is looked up again
        // when the lookup is done (its result may predate what made the check be asked for)
        guard !isLookingUpCurrentFile else {
            currentFileRecheckRequested = true
            return
        }
        isLookingUpCurrentFile = true
        currentFileRecheckRequested = false
        let lookUp = looksUpCurrentFile
        let watch = folderWatchGeneration
        Task { [weak self] in
            let state = await Task.detached(priority: .medium) { lookUp(lookup) }.value
            guard let self else { return }
            self.isLookingUpCurrentFile = false
            let recheck = self.currentFileRecheckRequested
            self.currentFileRecheckRequested = false
            // Not if another image is shown, a check was asked for meanwhile, or the folder was reopened or is
            // watched anew (the result was about the folder there before): look up again
            guard self.currentURL == url, !recheck, self.watchedFolder == lookup.watchedFolder,
                  self.folderWatchGeneration == watch else {
                self.checkCurrentFile()
                return
            }
            // Editing started meanwhile: it's checked when editing ends
            if !self.isEditing { self.checkCurrentFile(url, state: state) }
        }
    }

    /// What to look up for the shown image: the values are read on the main actor, the look-up is done off it
    struct CurrentFileLookup: Sendable {
        /// The shown image
        var url: URL
        /// The watched folder
        var watchedFolder: URL?
        /// The watched folder's file descriptor (to find where the folder went if it was renamed or moved)
        var watchedFolderFD: Int32?
    }

    /// What's found at the shown image's location, read off the main actor on network volumes
    struct CurrentFileState: Sendable {
        /// Whether a file is there
        var exists: Bool
        /// Whether it's on the Mac (false for an iCloud file not downloaded)
        var isDownloaded: Bool
        /// Whether the watched folder is still there (only read when the file is missing)
        var folderExists: Bool
        /// Where the watched folder is now if it was renamed or moved (only read when the file is missing)
        var movedFolder: URL? = nil
        /// Whether the image is in the watched folder, with symbolic links resolved (only read when the file is
        /// missing; the same folder can be written differently, as with /var and /private/var)
        var isInWatchedFolder: Bool = false
    }

    /// Reads what's at the image's location. Everything that waits on the file system is read here, so on a
    /// network volume none of it is read on the main actor
    nonisolated static func currentFileState(of lookup: CurrentFileLookup) -> CurrentFileState {
        let url = lookup.url
        guard FileManager.default.fileExists(atPath: url.path) else {
            let folder = lookup.watchedFolder
            return CurrentFileState(
                exists: false,
                isDownloaded: true,
                folderExists: folder.map { FileManager.default.fileExists(atPath: $0.path) } ?? true,
                movedFolder: folder.flatMap { folder in lookup.watchedFolderFD.flatMap { movedLocation(of: folder, fd: $0) } },
                isInWatchedFolder: folder.map {
                    url.deletingLastPathComponent().resolvingSymlinksInPath().path == $0.resolvingSymlinksInPath().path
                } ?? false)
        }
        return CurrentFileState(exists: true, isDownloaded: isDownloaded(url), folderExists: true)
    }

    /// Checks the shown image with what was found at its location
    private func checkCurrentFile(_ url: URL, state: CurrentFileState) {
        guard state.exists else {
            // If the folder was only renamed or moved, switch to the new location
            // (this may notice it before the folder watcher rereads the folder)
            if let moved = state.movedFolder {
                relocateFolder(to: moved)
                return
            }
            // If the whole watched folder is gone (e.g. its disk was ejected), remove all missing images at once.
            // Check this before comparing paths (for a path that no longer exists, /var and /private/var can't be resolved and look like different folders)
            if folderWatcher != nil, watchedFolder != nil, !state.folderExists {
                applyFolderListing(nil)
                return
            }
            // A file that disappeared from the watched folder is skipped without a warning, showing the next image in the same direction
            // (when moving to it before the folder watcher rebuilds the list; the slideshow doesn't stop either)
            if folderWatcher != nil, let watchedFolder, state.isInWatchedFolder {
                skipMissingUnlessRenamed(url, in: watchedFolder)
            } else {
                showMissingAlert(for: url)
            }
            return
        }
        // When it was returned to iCloud only after being listed (no longer on the Mac)
        guard state.isDownloaded else {
            stopSlideshow()
            removeFromList(url)
            showNotDownloadedAlert(for: url, removedFromList: true)
            return
        }
        // If the background check already found it readable (and it wasn't overwritten or replaced), don't check again
        let stamp = listedStamp(of: url)
        if validatedFiles[url] == stamp { return }
        // Check the contents in the background so the screen doesn't freeze on network folders and the like.
        // It may wait on ImageIO's internal work (.default), so fix it at .default to avoid priority inversion
        // (without .enforceQoS, the high priority of the requesting main thread would be inherited)
        let check = checksImageToShow
        Task { [weak self] in
            let readable = await Task.detached(priority: .medium) { check(url) }.value
            guard let self, self.files.contains(url) else { return }
            // Another file took its name while it was read (noticed by a reread): the result is about the file that
            // was there before. Check the one there now, if it's still shown (the background check covers the rest)
            guard self.listedStamp(of: url) == stamp else {
                if self.currentURL == url { self.checkCurrentFile() }
                return
            }
            if readable {
                self.validatedFiles[url] = stamp
                return
            }
            // Editing started meanwhile: check it again when editing ends
            if self.isEditing, self.currentURL == url { return }
            // If it moved to another image while checking, remove it from the list without a warning
            let isCurrent = self.currentURL == url
            if isCurrent { self.stopSlideshow() }
            self.reject(url)
            if isCurrent { self.showUnreadableAlert(for: url, removedFromList: true) }
        }
    }

    /// If a change to the list leaves only one compared image, that image (end the comparison and show it).
    /// The same as unchecking until only one is left
    /// - Parameter wasComparing: Whether it was comparing before the selection changed (by default, whether it is now)
    func lastComparedImage(remainingIn list: [URL], wasComparing: Bool? = nil) -> URL? {
        guard wasComparing ?? isComparing else { return nil }
        let remaining = compareSelection.filter(list.contains)
        return remaining.count == 1 ? remaining[0] : nil
    }

    /// When the shown image is missing, rereads the folder to check whether it was only renamed.
    /// If so, keeps showing it under the new name; otherwise skips to the next image
    /// The folder was found to be there when the image was looked up (if the whole folder is gone, all missing images
    /// are removed at once instead). Nothing here reads the file system on the main actor (it may be a network volume)
    func skipMissingUnlessRenamed(_ url: URL, in folder: URL) {
        // Without the file identifier there's no way to check, so skip right away
        guard let identifier = fileIdentifiers[url] else {
            skipMissing(url)
            return
        }
        Task { [weak self] in
            let links = self?.listedLinkNames ?? []
            let (listing, stillMissing) = await Task.detached(priority: .userInitiated) {
                (ViewerModel.listFolder(folder, includingLinks: links), !FileManager.default.fileExists(atPath: url.path))
            }.value
            // Do nothing if it moved to another image, the folder changed or the file came back while checking
            guard let self, self.currentURL == url, self.watchedFolder == folder, stillMissing else { return }
            if let listing, listing.identifiers.values.contains(identifier) {
                self.applyFolderListing(listing)   // Keep it as the renamed image
            } else if listing == nil {
                self.applyFolderListing(nil)       // The folder can't be read. Remove all missing images at once
            } else {
                self.skipMissing(url)
            }
        }
    }

    /// Removes a missing file from the list and skips it. When it was reached with Previous, shows the image before it
    func skipMissing(_ url: URL) {
        guard let removed = files.firstIndex(of: url) else { return }
        removeFromList(url)
        if lastStepDirection < 0, !files.isEmpty {
            index = max(0, removed - 1)
        } else if isSlideshowRunning, removed >= files.count, !files.isEmpty {
            // In a slideshow, the image after the last is the first (not the one before the missing image again)
            index = 0
        }
    }

    func showMissingAlert(for url: URL) {
        stopSlideshow()   // Stop the slideshow so warnings don't keep appearing
        removeFromList(url)
        showWarning(String(localized: "“\(url.lastPathComponent)” can’t be found."),
                    informativeText: String(localized: "The file may have been moved, renamed, or deleted. The image has been removed from the list."))
    }

    /// Warns that the content can't be read as an image
    func showUnreadableAlert(for url: URL, removedFromList: Bool) {
        showWarning(String(localized: "“\(url.lastPathComponent)” can’t be opened."),
                    informativeText: removedFromList
                        ? String(localized: "The file may be damaged, or it may not be an image. The image has been removed from the list.")
                        : String(localized: "The file may be damaged, or it may not be an image."))
    }

    /// Warns that the file isn't on the Mac (not downloaded)
    func showNotDownloadedAlert(for url: URL, removedFromList: Bool) {
        showWarning(String(localized: "“\(url.lastPathComponent)” can’t be opened because it isn’t downloaded to this Mac."),
                    informativeText: removedFromList
                        ? String(localized: "Download it in the Finder, then open it again. The image has been removed from the list.")
                        : String(localized: "Download it in the Finder, then open it again."))
    }

    /// Whether the file is on the Mac. false for files in iCloud Drive and the like that aren't downloaded
    /// (the content isn't read, so checking doesn't start a download)
    nonisolated static func isDownloaded(_ url: URL) -> Bool {
        // URL caches the values it read, so read the current state again
        var url = url
        url.removeAllCachedResourceValues()
        guard let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
            .ubiquitousItemDownloadingStatus else { return true }   // Not an iCloud file
        return status != .notDownloaded
    }

    // MARK: - Checking contents (ImageIO)


    /// Checks the listed images' contents bit by bit in the background, and removes unreadable ones from the list (without warning)
    func validateFilesInBackground() {
        validationGeneration += 1
        let generation = validationGeneration
        // Each with the file it's for: a result counts only if the same file is still listed under that name
        var stamps: [URL: FileStamp] = [:]
        let targets = files.filter { url in
            let stamp = listedStamp(of: url)
            guard validatedFiles[url] != stamp else { return false }
            stamps[url] = stamp
            return true
        }
        guard !targets.isEmpty else { return }

        // The background check isn't urgent, so fix it at .utility (so it doesn't inherit the requesting main thread's priority)
        Task { [weak self] in
            let batchSize = 20
            for start in stride(from: 0, to: targets.count, by: batchSize) {
                // Stop here if a new check has started
                guard let model = self, generation == model.validationGeneration else { return }
                _ = model

                let batch = Array(targets[start..<min(start + batchSize, targets.count)])
                // Whether an unreadable file is still there is also read here, not on the main actor: on a file
                // server that stopped answering, every file of the batch would be asked about there
                let results = await Task.detached(priority: .utility) {
                    batch.map { url in
                        let readable = ViewerModel.isReadableImage(url)
                        return (url, readable, readable || FileManager.default.fileExists(atPath: url.path))
                    }
                }.value
                guard let self, generation == self.validationGeneration else { return }
                for (url, readable, exists) in results {
                    // Removed from the list, or another file took its name meanwhile (a reread then checks that one)
                    guard let stamp = stamps[url], self.listedStamp(of: url) == stamp else { continue }
                    if readable {
                        self.validatedFiles[url] = stamp
                    } else if !exists {
                        // Not unreadable but gone (renamed or deleted).
                        // A renamed file is kept as the same image, so don't remove it here; leave it to the folder reread
                        continue
                    } else if url != self.currentURL {
                        self.reject(url)
                    } else if !self.isEditing {
                        // The shown image became unreadable (e.g. overwritten by another app): check it again,
                        // which warns and removes it. While editing, the original is kept open, so leave it
                        self.checkCurrentFile()
                    }
                }
            }
        }
    }

    /// Whether ImageIO can actually read the image. Reads only the beginning, not the whole file, to identify the format
    nonisolated static func isReadableImage(_ url: URL) -> Bool {
        // Don't check a file that left the Mac during the check: reading it would start a download
        // (it's removed from the list by the check before showing it)
        if let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
            .ubiquitousItemDownloadingStatus, status == .notDownloaded {
            return true
        }
        // ImageIO can't handle SVG, so identify it by <svg near the beginning. A file named .svg whose contents
        // ImageIO knows as another format (e.g. a PNG) is checked as that format below, as it's shown that way
        if url.pathExtension.lowercased() == "svg",
           ImageFormat.isReadWithNSImage(url, source: CGImageSourceCreateWithURL(url as CFURL, nil)) {
            // An SVG whose size can't be read (broken, or infinitely large) can't be shown
            guard isSVG(url) else { return false }
            // One NSImage can't read (e.g. malformed XML) can't be shown either: the canvas would stay blank
            guard let image = NSImage(contentsOf: url) else { return false }
            return ImageSize.representationsSize(of: image) != nil
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) != nil,
              CGImageSourceGetCount(source) > 0 else { return false }
        // A known type isn't enough: a file cut off after its header (a PNG with only its IHDR, a JPEG without its
        // scan) or with broken data has no pixel size, and decoding it fails, which would leave the canvas blank.
        // The canvas then tries NSImage, so such a file is readable only if NSImage reads it (as for SVG above)
        let props = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil)
            as? [CFString: Any]
        if let w = props?[kCGImagePropertyPixelWidth] as? Int, let h = props?[kCGImagePropertyPixelHeight] as? Int,
           w > 0, h > 0 {
            return true
        }
        guard let image = NSImage(contentsOf: url) else { return false }
        return ImageSize.representationsSize(of: image) != nil
    }

    /// Remembers images removed from the list while their files remain, and removes them from the list
    func reject(_ url: URL) {
        rejectedFiles[url] = modificationDates[url] ?? Self.modificationDates(of: [url])[url] ?? .distantPast
        removeFromList(url)
    }

    /// Whether the file is an SVG. Reads up to 64KB so it's found even after long comments or a DOCTYPE,
    /// and handles files saved as UTF-16 (with a BOM at the beginning)
    nonisolated private static func isSVG(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64 * 1024), !head.isEmpty else { return false }
        let text: String
        let isLittleEndian = head.starts(with: [0xFF, 0xFE])
        if isLittleEndian || head.starts(with: [0xFE, 0xFF]) {
            // UTF-16 combines two bytes into a character (LE has the low byte first, BE the high byte first)
            let body = Array(head.dropFirst(2))
            let units = stride(from: 0, to: body.count - 1, by: 2).map { i -> UInt16 in
                isLittleEndian ? UInt16(body[i]) | UInt16(body[i + 1]) << 8
                               : UInt16(body[i]) << 8 | UInt16(body[i + 1])
            }
            text = String(decoding: units, as: UTF16.self)
        } else {
            text = String(decoding: head, as: UTF8.self)
        }
        return text.range(of: "<svg", options: .caseInsensitive) != nil
    }

    /// Removes several images from the list at once. If the shown image is among them, shows the image at the same position as removing them one by one would
    func removeFromList(_ urls: [URL]) {
        let gone = Set(urls)
        guard !gone.isEmpty else { return }
        if gone.count == 1, let url = gone.first {
            removeFromList(url)
            return
        }
        // Change local copies and assign them once (each change to a published property notifies the views)
        var newRotations = rotations, newDates = modificationDates
        for url in gone {
            newRotations[url] = nil
            newDates[url] = nil
            validatedFiles[url] = nil
        }
        if newRotations.count != rotations.count { rotations = newRotations }
        if newDates.count != modificationDates.count { modificationDates = newDates }
        let remaining = files.filter { !gone.contains($0) }
        guard remaining.count != files.count else { return }
        let current = currentURL
        // The number removed before the shown image (to find the same position if the shown image is removed)
        let goneBefore = index.map { files.prefix($0).filter(gone.contains).count } ?? 0
        let oldIndex = index
        // If only one compared image is left, end the comparison and show it
        let lastCompared = lastComparedImage(remainingIn: remaining)
        files = remaining
        if files.count < 2 { stopSlideshow() }
        if files.isEmpty {
            index = nil
            showThumbnails = false
        } else if let lastCompared {
            index = files.firstIndex(of: lastCompared)
        } else if let current, let i = files.firstIndex(of: current) {
            index = i
        } else if let oldIndex {
            index = min(oldIndex - goneBefore, files.count - 1)
        }
    }

    /// Removes an image from the list (the thumbnail strip and the previous/next targets) and selects the image to show again
    /// (internal so tests can use it)
    func removeFromList(_ url: URL) {
        rotations[url] = nil
        modificationDates[url] = nil
        validatedFiles[url] = nil
        guard let removed = files.firstIndex(of: url) else { return }
        // If only one compared image is left, end the comparison and show it
        // (the list without it is made only while comparing: it goes through every image)
        if isComparing, let remaining = lastComparedImage(remainingIn: files.filter { $0 != url }) {
            files.remove(at: removed)
            index = files.firstIndex(of: remaining)
            return
        }
        files.remove(at: removed)
        if files.count < 2 { stopSlideshow() }
        if files.isEmpty {
            index = nil
            showThumbnails = false
        } else if let current = index {
            index = min(current > removed ? current - 1 : current, files.count - 1)
        }
    }
}
