import Foundation

/// 編集を始めた元の画像ファイルを、開いたまま持っておく。
/// 編集の途中で名前を変えられたり、移動・削除されたりしても、保存するときに元の大きさの画像を読めるように。
/// macOS では、開いたままのファイルは名前を変えても移動しても同じものを指し、削除されても閉じるまでは中身を読める
final class OriginalFile: Sendable {
    /// 編集を始めたときの場所
    let url: URL
    /// 開いたファイル（開けなかったときは -1）
    private let descriptor: Int32

    init(url: URL) {
        self.url = url
        descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    /// 今の場所。名前を変えたり移動したりしていれば、その先。削除されて見つからなければ nil
    var currentURL: URL? {
        guard descriptor >= 0 else {
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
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

    /// 元の大きさの画像を読める場所。今の場所にあればそこを、削除されていれば、開いたままの中身を一時フォルダに書き出して返す。
    /// isTemporary が true なら、使い終わったら folder ごと消す
    func readableURL() -> (url: URL, isTemporary: Bool)? {
        if let current = currentURL { return (current, false) }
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
        return (copy, true)
    }

    /// その場所にあるのが、開いているのと同じファイルか（同じ名前の別のファイルに置き換わっていないか）
    private func isOpenFile(at path: String) -> Bool {
        var opened = stat(), found = stat()
        guard fstat(descriptor, &opened) == 0, stat(path, &found) == 0 else { return false }
        return opened.st_dev == found.st_dev && opened.st_ino == found.st_ino
    }
}
