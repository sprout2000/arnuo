import Foundation

// 編集: 表示中の画像を編集画面で編集し、コピーとして保存する
extension ViewerModel {
    // MARK: 編集

    /// 編集画面を開いているか
    var isEditing: Bool { editSession != nil }

    /// 表示中の画像の編集を始める。回して見ていれば、その向きから始める
    func startEditing() {
        guard canExport, let url = currentURL else { return }
        if isExifShown { exifCloseRequest += 1 }
        editSession = EditSession(url: url, quarterTurns: currentRotation)
    }

    /// 編集をやめて、ふだんの表示に戻る（編集の内容は捨てる）
    func endEditing() {
        editSession = nil
    }

    /// 編集した画像を、名前と形式を選んでコピーとして保存する。保存できたら編集を終える（元のファイルは変えない）
    func saveEditedCopy() {
        guard let session = editSession else { return }
        let url = session.url
        let settings = session.settings
        // 背景を消したときは、透明を残せる PNG を最初に選んでおく
        let preferred: ExportFormat? = settings.background == .remove ? .png : nil
        presentSavePanel(for: url, size: nil, suffix: "-edited", preferredFormat: preferred, export: { destination, format in
            EditRenderer.export(from: url, settings: settings, to: destination, format: format)
        }, completion: { [weak self] in
            self?.endEditing()
        })
    }
}
