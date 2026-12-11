import Foundation

/// 編集を始めた元の画像ファイルを、開いたまま持っておく。
/// 編集の途中で名前を変えられたり、移動・削除されたりしても、保存するときに元の大きさの画像を読めるように。
/// macOS では、開いたままのファイルは名前を変えても移動しても同じものを指し、削除されても閉じるまでは中身を読める。
/// 開いたままだと、そのファイルのある外付けディスクを取り出せないので、取り出すときは中身を一時フォルダに写して閉じる
final class OriginalFile: @unchecked Sendable {
    /// 編集を始めたときの場所
    let url: URL
    /// ファイルのあるボリューム（取り出されるときに、閉じるかを決める）
    private let volume: URL?

    // 以下は lock で守る（保存は裏のスレッド、取り出しの知らせはメインスレッドで扱う）
    private let lock = NSLock()
    /// 開いたファイル（開けなかったときや、閉じたあとは -1）
    private var descriptor: Int32
    /// ディスクを取り出すために閉じたとき、写しておいた中身
    private var detachedCopy: URL?

    init(url: URL) {
        self.url = url
        volume = (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume
        descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
        if let detachedCopy { try? FileManager.default.removeItem(at: detachedCopy.deletingLastPathComponent()) }
    }

    /// 今の場所。名前を変えたり移動したりしていれば、その先。削除されて見つからなければ nil
    var currentURL: URL? {
        lock.withLock { currentURLLocked }
    }

    /// 元の大きさの画像を読める場所。
    /// - 今の場所にあれば、そこを返す
    /// - ディスクを取り出すために閉じていれば、写しておいた中身を返す
    /// - 削除されていれば、開いたままの中身を一時フォルダに書き出して返す（isTemporary が true。使い終わったら folder ごと消す）
    func readableURL() -> (url: URL, isTemporary: Bool)? {
        lock.withLock {
            if let current = currentURLLocked { return (current, false) }
            if let detachedCopy { return (detachedCopy, false) }
            guard let copy = copyContentsLocked() else { return nil }
            return (copy, true)
        }
    }

    /// そのボリュームが取り出されるなら、中身を一時フォルダに写してから閉じる（取り出しを妨げないように）
    /// - Returns: 閉じたか
    @discardableResult
    func release(ifOn volume: URL) -> Bool {
        guard let mine = self.volume,
              mine.resolvingSymlinksInPath().standardizedFileURL.path
                == volume.resolvingSymlinksInPath().standardizedFileURL.path else { return false }
        return lock.withLock {
            guard descriptor >= 0 else { return false }
            detachedCopy = copyContentsLocked()
            close(descriptor)
            descriptor = -1
            return true
        }
    }

    // MARK: - lock の中で使う

    private var currentURLLocked: URL? {
        guard descriptor >= 0 else {
            // 閉じたあと（取り出したあと）は、元の場所にまだあればそこを使う
            return detachedCopy == nil && FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if fcntl(descriptor, F_GETPATH, &buffer) != -1 {
            // 終わりの 0 までを、UTF-8 の文字列として読む
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let path = String(decoding: bytes, as: UTF8.self)
            if !path.isEmpty, isOpenFile(at: path) { return URL(fileURLWithPath: path) }
        }
        // 削除されたあとも前の場所が返ることがあるので、同じファイルかを確かめてから使う
        return isOpenFile(at: url.path) ? url : nil
    }

    /// 開いたままの中身を、一時フォルダの中の新しいフォルダに書き出す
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

    /// その場所にあるのが、開いているのと同じファイルか（同じ名前の別のファイルに置き換わっていないか）
    private func isOpenFile(at path: String) -> Bool {
        var opened = stat(), found = stat()
        guard fstat(descriptor, &opened) == 0, stat(path, &found) == 0 else { return false }
        return opened.st_dev == found.st_dev && opened.st_ino == found.st_ino
    }
}
