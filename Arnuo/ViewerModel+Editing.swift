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
        // 編集中は元のファイルを開いたままにするので、外付けディスクを取り出すときに閉じられるようにする
        VolumeUnmountWatcher.shared.start()
    }

    /// 編集をやめて、ふだんの表示に戻る（編集の内容は捨てる）
    func endEditing() {
        ColorPanel.shared.close()
        editSession = nil
    }

    /// 編集した画像を、名前と形式を選んでコピーとして保存する。保存できたら編集を終える（元のファイルは変えない）
    func saveEditedCopy() {
        guard let session = editSession, !session.isSaving else { return }
        // 保存するときは、背景の色を選ぶ「カラー」パネルを閉じる（保存ダイアログの邪魔にならないように）
        ColorPanel.shared.close()
        let original = session.original
        let settings = session.settings
        // 編集中に名前を変えたり移動したりしていれば、今の名前とフォルダを最初に出す（ゴミ箱に移されていたら、元の場所）
        let current = original.currentURL.flatMap { $0.path.contains("/.Trash/") ? nil : $0 }
        // 背景を消したときは、透明を残せる PNG を最初に選んでおく
        let preferred: ExportFormat? = settings.background == .remove ? .png : nil
        presentSavePanel(for: current ?? session.url, directory: current?.deletingLastPathComponent(),
                         size: nil, suffix: "-edited", preferredFormat: preferred, started: {
            // 大きな画像では書き出しに数秒かかる。その間に加えた変更が、閉じたときに消えないよう、編集できなくする
            session.isSaving = true
        }, export: { destination, format in
            // 元のファイルは、編集中に名前を変えられたり、削除されたりしていても、開いたままの中身から読む
            guard let source = original.readableURL() else { return false }
            defer { if source.isTemporary { try? FileManager.default.removeItem(at: source.url.deletingLastPathComponent()) } }
            return EditRenderer.export(from: source.url, settings: settings, to: destination, format: format)
        }, completion: { [weak self, weak session] saved in
            guard let self, let session else { return }
            self.finishSavingEditedCopy(session, saved: saved)
        })
    }

    /// 編集した画像の保存が終わったとき。保存できたら、その編集を終える。
    /// 保存を始めた編集がもう閉じられ、別の編集が始まっていれば、そちらは閉じない
    /// （テストから使えるよう internal にしている）
    func finishSavingEditedCopy(_ session: EditSession, saved: Bool) {
        session.isSaving = false
        if saved, editSession === session { endEditing() }
    }
}
