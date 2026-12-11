import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// 比較表示: サムネイルのチェックボックスで選んだ画像を並べて比べる
extension ViewerModel {
    // MARK: - 比較表示

    /// 一度に並べて比べられる画像の数
    nonisolated static let maxCompareCount = 4


    /// 画像を並べて比べているか（2 枚以上選んでいるとき）
    var isComparing: Bool { compareSelection.count >= 2 }

    /// 並べて表示する画像。選んだ順ではなく、サムネイルと同じ順に左から並べる
    var compareURLs: [URL] {
        compareSelection.sorted { (files.firstIndex(of: $0) ?? .max) < (files.firstIndex(of: $1) ?? .max) }
    }

    /// これ以上、比較する画像を選べないか（上限まで選んでいる）
    var isCompareSelectionFull: Bool { compareSelection.count >= Self.maxCompareCount }

    /// 比較する画像として選ぶ・外す。上限まで選んでいるときは、新しく選べない。
    /// - まだ何も選んでいないときにほかの画像を選ぶと、表示中の画像も一緒に選び、2 枚を並べる
    ///   （表示中の画像のサムネイルには、チェックボックスを出さない）
    /// - 外して 1 枚だけ残ったら、比較をやめて、残った画像を表示する
    func toggleCompare(_ url: URL) {
        guard !isSlideshowRunning, files.contains(url) else { return }
        if let i = compareSelection.firstIndex(of: url) {
            compareSelection.remove(at: i)
            if compareSelection.count == 1, let remaining = compareSelection.first {
                compareSelection = []
                // スライドせずに切り替える（並べていた画像の 1 枚が、そのまま 1 枚の表示になる）
                index = files.firstIndex(of: remaining)
            }
        } else if compareSelection.isEmpty {
            // 表示中の画像そのものは選ばない（1 枚では比べられない）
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
        // 並べて表示し始めたら、表示中の画像の Exif 情報は閉じる
        if isComparing, isExifShown { exifCloseRequest += 1 }
    }

    /// 比較をやめて、選んだ画像をすべて外す（Esc）。
    /// 表示していた画像が並べた画像に残っていればその画像に戻り、外していれば並べていたいちばん左の画像を表示する
    func endComparison() {
        if let current = currentURL, !compareSelection.contains(current),
           let first = compareURLs.first, let i = files.firstIndex(of: first) {
            // スライドせずに切り替える（並べていたいちばん左の画像が、そのまま 1 枚の表示になる）
            index = i
        }
        compareSelection = []
    }

    /// 画像ごとの表示上の回転（比較表示で、回して見ていた画像を同じ向きで並べる）
    func rotation(of url: URL) -> Int {
        rotations[url] ?? 0
    }
}
