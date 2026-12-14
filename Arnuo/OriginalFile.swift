import Foundation

/// Keeps the original image file being edited open,
/// so the full-size image can be read when saving even if it was renamed, moved or deleted while editing.
/// On macOS, an open file still refers to the same file after a rename or move, and can be read until closed even if deleted.
/// While it's open, the external disk holding it can't be ejected, so on eject its contents are copied to a temporary folder and it's closed
final class OriginalFile: @unchecked Sendable {
    /// The location when editing started
    let url: URL
    /// The volume holding the file (decides whether to close it when a volume is ejected).
    /// For a symbolic link, the volume of the file it points to (the one that's open)
    private let volume: URL?
    /// Whether it was opened through a symbolic link. Its location is then the link's: the open file's own path
    /// is the target's, which isn't where the image was opened from
    private let isLink: Bool

    // Protected by lock (saving happens on a background thread, eject notifications on the main thread)
    private let lock = NSLock()
    /// The open file (-1 if it couldn't be opened or after closing)
    private var descriptor: Int32
    /// The contents copied when the file was closed to eject its disk
    private var detachedCopy: URL?
    /// How many reads (saves) are reading the file at its location on its disk. Meanwhile the disk isn't released
    private var readersOnDisk = 0

    /// What release(ifOn:) did
    enum Release: Equatable {
        /// Not open on that disk (another disk, or already closed): nothing to do
        case notHeld
        /// Copied aside and closed: the disk can be ejected
        case released
        /// Being read on that disk (a save is running): the disk shouldn't be ejected until it ends
        case busy
    }

    init(url: URL) {
        self.url = url
        isLink = ViewerModel.isSymbolicLink(url)
        let file = isLink ? url.resolvingSymlinksInPath() : url
        volume = (try? file.resourceValues(forKeys: [.volumeURLKey]))?.volume
        descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
        if let detachedCopy { try? FileManager.default.removeItem(at: detachedCopy.deletingLastPathComponent()) }
    }

    /// The current location: where it was renamed or moved to. nil if it was deleted and can't be found
    var currentURL: URL? {
        lock.withLock { currentURLLocked }
    }

    /// Where the full-size image can be read.
    /// - If it's at its current location, that location
    /// - If it was closed to eject its disk, the copied contents
    /// - If it was deleted, its open contents written to a temporary folder (isTemporary is true; remove the folder when done)
    func readableURL() -> (url: URL, isTemporary: Bool)? {
        lock.withLock { readableURLLocked }
    }

    /// Runs body with where the full-size image can be read (as readableURL), and removes a temporary copy afterward.
    /// Saving reads the file several times (decoding, the subject mask, then the Exif information), so while body
    /// reads it at its location, its disk isn't released for ejecting (release(ifOn:) says busy).
    /// nil if it can't be read
    func read<T>(_ body: (URL) -> T) -> T? {
        let source: (url: URL, isTemporary: Bool, isOnDisk: Bool)? = lock.withLock {
            guard let source = readableURLLocked else { return nil }
            // Its location on the disk (not the copy made for an eject, nor a temporary copy of a deleted file)
            let isOnDisk = !source.isTemporary && source.url != detachedCopy
            if isOnDisk { readersOnDisk += 1 }
            return (source.url, source.isTemporary, isOnDisk)
        }
        guard let source else { return nil }
        defer {
            if source.isOnDisk { lock.withLock { readersOnDisk -= 1 } }
            if source.isTemporary { try? FileManager.default.removeItem(at: source.url.deletingLastPathComponent()) }
        }
        return body(source.url)
    }

    /// If that volume is being ejected, copies the contents to a temporary folder and closes the file (so the eject isn't blocked).
    /// While a save reads the file on that volume, nothing is done and busy is returned: the eject should wait for it
    @discardableResult
    func release(ifOn volume: URL) -> Release {
        guard let mine = self.volume,
              mine.resolvingSymlinksInPath().standardizedFileURL.path
                == volume.resolvingSymlinksInPath().standardizedFileURL.path else { return .notHeld }
        return lock.withLock {
            if readersOnDisk > 0 { return .busy }
            guard descriptor >= 0 else { return .notHeld }
            detachedCopy = copyContentsLocked()
            close(descriptor)
            descriptor = -1
            return .released
        }
    }

    // MARK: - Used while holding lock

    private var readableURLLocked: (url: URL, isTemporary: Bool)? {
        if let current = currentURLLocked { return (current, false) }
        if let detachedCopy { return (detachedCopy, false) }
        guard let copy = copyContentsLocked() else { return nil }
        return (copy, true)
    }

    private var currentURLLocked: URL? {
        guard descriptor >= 0 else {
            // After closing (after an eject), use the original location if the file is still there
            return detachedCopy == nil && FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        // Opened through a symbolic link: the link's location while it still points to the open file
        // (a renamed or removed link can't be followed; then the contents are read from the open file)
        if isLink { return isOpenFile(at: url.path) ? url : nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if fcntl(descriptor, F_GETPATH, &buffer) != -1 {
            // Read up to the terminating 0 as a UTF-8 string
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let path = String(decoding: bytes, as: UTF8.self)
            if !path.isEmpty, isOpenFile(at: path) { return URL(fileURLWithPath: path) }
        }
        // The old location may still be returned after a deletion, so check it's the same file before using it
        return isOpenFile(at: url.path) ? url : nil
    }

    /// Writes the open contents to a new folder inside the temporary folder
    private func copyContentsLocked() -> URL? {
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        guard (try? handle.seek(toOffset: 0)) != nil,
              let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: copy)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        return copy
    }

    /// Whether the file at that path is the one that's open (not replaced by another file with the same name)
    private func isOpenFile(at path: String) -> Bool {
        var opened = stat(), found = stat()
        guard fstat(descriptor, &opened) == 0, stat(path, &found) == 0 else { return false }
        return opened.st_dev == found.st_dev && opened.st_ino == found.st_ino
    }
}
