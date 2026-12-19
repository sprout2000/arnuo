import Foundation

/// The listed images and their file identifiers at one moment (to find the images again after the folder changed)
struct ListedFiles: Sendable, Equatable {
    var files: [URL]
    /// File identifiers (inodes), which stay the same when a file is renamed
    var identifiers: [URL: UInt64]
}

/// Where each image listed earlier is now, after the folder changed.
///
/// This is the one rule for telling a renamed image from a file saved anew; the folder reread (keeping the shown image,
/// rotations and the comparison) and the actions that find their image again afterwards (Move to Trash, Resize Image)
/// all use it, so they always agree on which file an image is. Judged by name and file identifier:
///
/// | What happened | Where the image is |
/// |---|---|
/// | Unchanged, or saved over (a new file under its name, also when the old one was kept as a backup under another name) | Its name |
/// | Renamed, or names swapped (the file it was is under another name, and its name is gone or holds a file listed before) | The new name |
/// | Deleted, or another listed file was renamed over it | Gone (nil) |
struct FileTracker {
    private let listed: Set<URL>
    private let identifiers: [URL: UInt64]
    private let earlierIdentifiers: [URL: UInt64]
    /// The identifiers of all the files listed earlier
    private let earlierFiles: Set<UInt64>
    /// The names that are new or now hold another file, by the identifier of the file they hold
    private let arrivals: [UInt64: URL]

    init(from earlier: ListedFiles, to now: ListedFiles) {
        listed = Set(now.files)
        identifiers = now.identifiers
        earlierIdentifiers = earlier.identifiers
        earlierFiles = Set(earlier.identifiers.values)
        var arrivals: [UInt64: URL] = [:]
        for url in now.files {
            guard let identifier = now.identifiers[url], earlier.identifiers[url] != identifier else { continue }
            arrivals[identifier] = url
        }
        self.arrivals = arrivals
    }

    /// Whether any file arrived under a new name or another file's name (if not, no image moved)
    var hasArrivals: Bool { !arrivals.isEmpty }

    /// Where the image listed earlier at url is now. nil if it's gone
    func location(of url: URL) -> URL? {
        let isListed = listed.contains(url)
        // Without its file identifier it can only be found by its name
        guard let identifier = earlierIdentifiers[url] else { return isListed ? url : nil }
        let current = identifiers[url]
        // Still there (or its identifier isn't known now)
        if isListed, current == nil || current == identifier { return url }
        // Its name holds a file that wasn't listed: saved anew under the name (also after keeping the old file as a backup
        // under another name). The image stays at its name; the backup is a new file
        if isListed, let current, !earlierFiles.contains(current) { return url }
        // Its name is gone or holds another listed file (renamed over it, or names swapped): follow the file it was
        return arrivals[identifier]
    }
}

extension Dictionary {
    /// The same values under the keys transform gives (moving what belongs to files to their new names); keys it
    /// gives nil for are dropped. When two keys become the same one, the first one met keeps its value
    func compactMapKeys(_ transform: (Key) -> Key?) -> [Key: Value] {
        var result: [Key: Value] = [:]
        result.reserveCapacity(count)
        for (key, value) in self {
            if let newKey = transform(key), result[newKey] == nil { result[newKey] = value }
        }
        return result
    }
}
