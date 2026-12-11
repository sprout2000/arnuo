import AppKit
import SwiftUI

// MARK: - 比較表示

/// サムネイルのチェックボックスで選んだ画像（2〜4 枚）を並べて表示する。
/// どれか 1 枚を拡大・移動すると、ほかの画像も同じように動く
struct CompareView: View {
    @ObservedObject var model: ViewerModel
    @StateObject private var sync = CompareZoomSync()

    var body: some View {
        let urls = model.compareURLs
        VStack(spacing: Self.spacing) {
            ForEach(Self.rows(of: urls), id: \.self) { row in
                HStack(spacing: Self.spacing) {
                    ForEach(row, id: \.self) { url in
                        ComparePane(url: url,
                                    modified: model.modificationDates[url],
                                    rotation: model.rotation(of: url),
                                    // 先頭の画像を、下部ツールバーの縮尺率やキー操作の対象にする
                                    isPrimary: url == urls.first,
                                    sync: sync,
                                    model: model)
                    }
                }
            }
        }
        .padding(Self.spacing)
        // 並べる画像が変わったら、すべてウィンドウに合わせた表示に戻す（見え方をそろえ直す）
        .onChange(of: urls) { sync.resetAll() }
    }

    /// 画像と画像の間と、まわりの余白。画像をできるだけ大きく見せつつ、
    /// 似た画像を並べても境目が分かるだけの幅を残す
    static let spacing: CGFloat = 4

    /// 並べ方。4 枚のときは 2 × 2、それ以外は横 1 列
    static func rows(of urls: [URL]) -> [[URL]] {
        let columns = urls.count == 4 ? 2 : max(urls.count, 1)
        return stride(from: 0, to: urls.count, by: columns).map {
            Array(urls[$0..<min($0 + columns, urls.count)])
        }
    }
}

/// 比較表示の画像どうしで、拡大率と表示位置をそろえる
@MainActor
final class CompareZoomSync: ObservableObject {
    /// 並べている画像のビュー（閉じたものは自動的に外れる）
    private let views = NSHashTable<CanvasView>.weakObjects()
    /// いまの拡大率と位置（あとから読み込み終えた画像を合わせるのに使う）
    private(set) var state: (zoomFactor: CGFloat, relativeOffset: CGPoint)?

    func register(_ view: CanvasView) {
        views.add(view)
    }

    /// どれか 1 枚の拡大率か位置が変わったら、ほかの画像を同じようにする
    func viewChanged(_ source: CanvasView, zoomFactor: CGFloat, relativeOffset: CGPoint) {
        state = (zoomFactor, relativeOffset)
        for view in views.allObjects where view !== source {
            view.applySyncedView(zoomFactor: zoomFactor, relativeOffset: relativeOffset)
        }
    }

    /// すべての画像を、ウィンドウに合わせた表示に戻す
    func resetAll() {
        state = nil
        for view in views.allObjects {
            view.resetZoom(animated: false, byUser: false)
        }
    }
}

/// 比較表示の 1 枚分。ふだんの表示と同じ CanvasView を使う（拡大・移動・ダブルクリックなどの操作も同じ）
private struct ComparePane: NSViewRepresentable {
    let url: URL
    let modified: Date?
    let rotation: Int
    let isPrimary: Bool
    let sync: CompareZoomSync
    let model: ViewerModel

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView()
        view.allowsSwipe = false   // スワイプで前後の画像へは移らない
        view.onViewChange = { [weak sync, weak view] zoomFactor, relativeOffset in
            guard let sync, let view else { return }
            sync.viewChanged(view, zoomFactor: zoomFactor, relativeOffset: relativeOffset)
        }
        view.syncedViewState = { [weak sync] in sync?.state }
        sync.register(view)
        update(view)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        update(view)
    }

    private func update(_ view: CanvasView) {
        view.quarterTurns = rotation
        view.source = .init(url: url, modified: modified)
        if isPrimary {
            // 先頭の画像の縮尺を、下部ツールバーの縮尺率とスライダーに出す。
            // キーやツールバーのズームはこの画像に対して行い、ほかの画像はそれに合わせて動く
            view.onZoomStateChange = { [weak model] scale, minScale, maxScale in
                model?.updateZoomState(scale: scale, minScale: minScale, maxScale: maxScale)
            }
            model.canvas = view
        } else {
            view.onZoomStateChange = nil
        }
        // どの画像でズームしても、フルスクリーンの縮尺率の表示を出す
        view.onUserZoom = { [weak model] in model?.zoom.noteUserZoom() }
    }
}
