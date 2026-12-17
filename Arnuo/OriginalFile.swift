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
    /// For a symbolic link, the volume holding the link itself. Saves read through the link, so while one runs,
    /// ejecting this volume is refused too, even when the file it points to is on another one
    private let linkVolume: URL?
    /// Where the contents are copied when the file is closed for an eject, or read after a deletion
    private let copyRoot: URL
    /// How long ago the file must have last changed for a copy made in the background to be trusted (see makePreparedCopy)
    private let settleTime: TimeInterval

    // Protected by lock (saving happens on a background thread, eject notifications on the main thread).
    // A condition, so an eject can wait for a copy being made in the background to end
    private let lock = NSCondition()
    /// The open file (-1 if it couldn't be opened or after closing)
    private var descriptor: Int32
    /// The contents copied when the file was closed to eject its disk
    private var detachedCopy: URL?
    /// How many reads (saves) are reading the file at its location on its disk. Meanwhile the disk isn't released
    private var readersOnDisk = 0
    /// A copy of the contents made in the background (prepareForEject), and the open file's size and modification
    /// time it was made from. An eject then only has to close the file: copying a large file while the eject waits
    /// would hold up the main thread, where the eject is approved. Not used if the file changed since
    private var preparedCopy: (url: URL, stamp: ContentStamp)?
    /// Whether a copy is being made in the background. It reads a duplicate of the descriptor, which also keeps the
    /// disk in use, so an eject waits until it ends (see release(ifOn:))
    private var isCopying = false
    /// Set when editing ends: a copy being made in the background stops at its next piece, and no new one starts
    private var stopsCopying = false
    /// Whether prepareForEject was called (for tests)
    private var startedPreparing = false

    /// The priority of the copy made in the background. Not utility: its reads would be throttled when the disk is busy,
    /// and an eject that arrives meanwhile waits for the copy on the main thread (an NSCondition doesn't raise the
    /// copy's priority while waiting). It starts once the preview has loaded, so it doesn't slow that down
    private static let preparationQoS = DispatchQoS.QoSClass.userInitiated

    /// The open file's size and modification time, to tell whether a copy made earlier still has its contents
    private struct ContentStamp: Equatable {
        let size: off_t
        let seconds: Int
        let nanoseconds: Int

        /// The modification time, in seconds since 1970
        var modified: TimeInterval { TimeInterval(seconds) + TimeInterval(nanoseconds) / 1_000_000_000 }
    }

    /// What release(ifOn:) did
    enum Release: Equatable {
        /// Not open on that disk (another disk, or already closed): nothing to do
        case notHeld
        /// Copied aside and closed: the disk can be ejected
        case released
        /// Being read on that disk (a save is running), or its contents couldn't be copied aside:
        /// the disk shouldn't be ejected yet
        case busy
    }

    /// - Parameters:
    ///   - copyRoot: The folder for copies of the contents (tests use their own, or one that can't be written)
    ///   - volumeOf: Finds the volume holding a location (tests use made-up volumes, as their files share one)
    ///   - settleTime: See makePreparedCopy (tests use 0 for files they just wrote)
    init(url: URL, copyRoot: URL = OriginalFile.copiesRoot,
         volumeOf: (URL) -> URL? = { (try? $0.resourceValues(forKeys: [.volumeURLKey]))?.volume },
         settleTime: TimeInterval = 10) {
        self.url = url
        self.copyRoot = copyRoot
        self.settleTime = settleTime
        isLink = ViewerModel.isSymbolicLink(url)
        let file = isLink ? url.resolvingSymlinksInPath() : url
        volume = volumeOf(file)
        // The link's own volume is its folder's (a link's resource values would describe the file it points to)
        linkVolume = isLink ? volumeOf(url.deletingLastPathComponent()) : nil
        descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
    }

    /// The folder for copies of originals. They're removed when editing ends, but quitting while editing exits without
    /// that (the session isn't released first), so leftovers from the previous launch are removed on first use (at launch)
    nonisolated static let copiesRoot: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArnuoOriginals", isDirectory: true)
        try? FileManager.default.removeItem(at: url)
        return url
    }()

    /// Removes copies of originals left from the previous launch (called at launch)
    nonisolated static func removeLeftoverCopies() {
        _ = copiesRoot
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
        if let detachedCopy { try? FileManager.default.removeItem(at: detachedCopy.deletingLastPathComponent()) }
        if let preparedCopy { try? FileManager.default.removeItem(at: preparedCopy.url.deletingLastPathComponent()) }
    }

    /// If the file is on a disk that can be ejected (an external or network disk), copies its contents aside in the
    /// background, so ejecting the disk later only has to close the file (see preparedCopy)
    func prepareForEject() {
        lock.withLock { startedPreparing = true }
        DispatchQueue.global(qos: Self.preparationQoS).async { [weak self] in
            guard let self, let volume = self.volume,
                  let values = try? volume.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsEjectableKey,
                                                                    .volumeIsRemovableKey, .volumeIsLocalKey]),
                  values.volumeIsEjectable == true || values.volumeIsRemovable == true
                    || values.volumeIsInternal == false || values.volumeIsLocal == false else { return }
            self.prepareCopy(attemptsLeft: 3)
        }
    }

    /// Makes the copy for an eject, trying again later (a few times) while the file has changed too recently
    private func prepareCopy(attemptsLeft: Int) {
        guard let wait = makePreparedCopy(), attemptsLeft > 1 else { return }
        DispatchQueue.global(qos: Self.preparationQoS).asyncAfter(deadline: .now() + wait) { [weak self] in
            self?.prepareCopy(attemptsLeft: attemptsLeft - 1)
        }
    }

    /// Stops a copy being made in the background, and doesn't start another (when editing ends). The copy stops
    /// at its next piece and closes its descriptor, so the disk isn't kept in use for a session that's gone
    func stopPreparing() {
        lock.withLock { stopsCopying = true }
    }

    /// Copies the contents aside for an eject (on a background thread). The lock isn't held while copying, so an eject
    /// or a save isn't held up meanwhile; the copy reads its own descriptor at explicit offsets.
    /// The copy is kept only if the file's size and modification time are the same before and after copying, and it
    /// last changed at least settleTime before copying began. Some disks keep modification times only to the second
    /// (HFS+) or two (FAT, exFAT), so a file rewritten with the same size soon after an earlier change could keep its
    /// time; once that change is older than this, any later write gets a new time (the margin also allows for a
    /// network disk's clock running a little behind). (Internal so tests can make one without an ejectable disk)
    /// - Parameter afterEachPiece: Called after each piece is copied (tests pause the copy there)
    /// - Returns: How long to wait before trying again, if the file changed too recently to copy now; otherwise nil
    @discardableResult
    func makePreparedCopy(afterEachPiece: () -> Void = {}) -> TimeInterval? {
        let reading: Int32 = lock.withLock {
            guard descriptor >= 0, preparedCopy == nil, !isCopying, !stopsCopying else { return -1 }
            let reading = dup(descriptor)
            isCopying = reading >= 0
            return reading
        }
        guard reading >= 0 else { return nil }
        // The copy made, and the stamp it was made from (if it should be kept)
        var made: (url: URL, stamp: ContentStamp)?
        // Closes the duplicate before an eject waiting for it goes on (so the disk is no longer in use by it),
        // and keeps the copy in the same step, so that eject can use it
        defer {
            let unused: URL? = lock.withLock {
                // Whether the file is as it was when the copy began (read before closing the duplicate)
                let unchanged = made.map { Self.contentStamp(of: reading) == $0.stamp } ?? false
                close(reading)
                isCopying = false
                lock.broadcast()
                guard let made else { return nil }
                // Changed while it was being copied (the copy may mix old and new contents), closed for an eject
                // meanwhile (that made its own copy), another copy was made, or editing ended
                guard unchanged, descriptor >= 0, preparedCopy == nil, !stopsCopying else { return made.url }
                preparedCopy = made
                return nil
            }
            if let unused { try? FileManager.default.removeItem(at: unused.deletingLastPathComponent()) }
        }
        let start = Date().timeIntervalSince1970
        guard let before = Self.contentStamp(of: reading) else { return nil }
        let age = start - before.modified
        // A time ahead of this Mac's clock (a network disk's clock running ahead) waits until it's settleTime old too
        if settleTime > 0, age < settleTime { return settleTime - age }
        guard let copy = copyContents(of: reading, shouldContinue: {
            afterEachPiece()
            return lock.withLock { !stopsCopying }
        }) else { return nil }
        made = (copy, before)
        return nil
    }

    /// Whether prepareForEject was called (for tests)
    var hasStartedPreparing: Bool {
        lock.withLock { startedPreparing }
    }

    /// Whether a copy made in the background is ready for an eject (for tests)
    var hasPreparedCopy: Bool {
        lock.withLock { preparedCopy != nil }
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
    /// Returns busy, doing nothing, while a save reads the file on that volume (also through a symbolic link on it),
    /// or if the contents couldn't be copied (e.g. the startup disk is full): closing the file then would leave
    /// nothing to save the edits from. The eject should wait
    @discardableResult
    func release(ifOn volume: URL) -> Release {
        func isSame(_ mine: URL?) -> Bool {
            guard let mine else { return false }
            return mine.resolvingSymlinksInPath().standardizedFileURL.path
                == volume.resolvingSymlinksInPath().standardizedFileURL.path
        }
        let holdsFile = isSame(self.volume)
        guard holdsFile || isSame(linkVolume) else { return .notHeld }
        return lock.withLock {
            // A copy being made in the background keeps the disk in use with its own descriptor: wait until it ends,
            // then use it. That takes less time than copying the file again here. Only while the answer depends on it
            // (the eject is approved on the main thread, which waits meanwhile): not during a save, or for the link's disk
            while isCopying, readersOnDisk == 0, holdsFile, descriptor >= 0 { lock.wait() }
            if readersOnDisk > 0 { return .busy }
            // Only the link is on that volume: nothing is open there. Once it's gone, the open contents are read
            guard holdsFile, descriptor >= 0 else { return .notHeld }
            // The copy made in the background, if the file hasn't changed since; otherwise copy it now
            var reused: URL?
            if let prepared = preparedCopy {
                preparedCopy = nil
                if Self.contentStamp(of: descriptor) == prepared.stamp {
                    reused = prepared.url
                } else {
                    try? FileManager.default.removeItem(at: prepared.url.deletingLastPathComponent())
                }
            }
            guard let copy = reused ?? copyContentsLocked() else { return .busy }
            detachedCopy = copy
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
        return copyContents(of: descriptor)
    }

    /// Writes the contents of an open file to a new folder inside the temporary folder, a piece at a time (a large
    /// image isn't read into memory whole). Reads at explicit offsets, so the descriptor's position doesn't matter.
    /// nil if it can't be read, is empty, or can't be written
    /// - Parameter shouldContinue: Asked after each piece; false stops the copy (it then returns nil)
    private func copyContents(of descriptor: Int32, shouldContinue: () -> Bool = { true }) -> URL? {
        let folder = copyRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              FileManager.default.createFile(atPath: copy.path, contents: nil),
              let output = try? FileHandle(forWritingTo: copy) else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        let chunk = 4 * 1024 * 1024
        var buffer = [UInt8](repeating: 0, count: chunk)
        var offset: off_t = 0
        var succeeded = true
        while true {
            let count = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, chunk, offset) }
            if count == 0 { break }
            guard count > 0, (try? output.write(contentsOf: Data(buffer[0..<count]))) != nil else {
                succeeded = false
                break
            }
            offset += off_t(count)
            if !shouldContinue() {
                succeeded = false
                break
            }
        }
        try? output.close()
        guard succeeded, offset > 0 else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        return copy
    }

    /// The open file's size and modification time. nil if it can't be read
    private static func contentStamp(of descriptor: Int32) -> ContentStamp? {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        return ContentStamp(size: info.st_size, seconds: info.st_mtimespec.tv_sec,
                            nanoseconds: info.st_mtimespec.tv_nsec)
    }

    /// Whether the file at that path is the one that's open (not replaced by another file with the same name)
    private func isOpenFile(at path: String) -> Bool {
        var opened = stat(), found = stat()
        guard fstat(descriptor, &opened) == 0, stat(path, &found) == 0 else { return false }
        return opened.st_dev == found.st_dev && opened.st_ino == found.st_ino
    }
}
