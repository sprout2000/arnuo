import AppKit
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
        BackgroundColorPanel.shared.close()
        editSession = nil
    }

    /// 編集した画像を、名前と形式を選んでコピーとして保存する。保存できたら編集を終える（元のファイルは変えない）
    func saveEditedCopy() {
        guard let session = editSession, !session.isSaving else { return }
        // 保存するときは、背景の色を選ぶ「カラー」パネルを閉じる（保存ダイアログの邪魔にならないように）
        BackgroundColorPanel.shared.close()
        let url = session.url
        let settings = session.settings
        // 背景を消したときは、透明を残せる PNG を最初に選んでおく
        let preferred: ExportFormat? = settings.background == .remove ? .png : nil
        presentSavePanel(for: url, size: nil, suffix: "-edited", preferredFormat: preferred, started: {
            // 大きな画像では書き出しに数秒かかる。その間に加えた変更が、閉じたときに消えないよう、編集できなくする
            session.isSaving = true
        }, export: { destination, format in
            EditRenderer.export(from: url, settings: settings, to: destination, format: format)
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

    // MARK: 終了

    /// アプリを終了しようとしたとき（⌘Q など）の答え。
    /// 編集中で変更があれば、破棄してよいかを尋ねる。保存している間は、終了しない
    func replyToTermination() -> NSApplication.TerminateReply {
        guard let session = editSession else { return .terminateNow }
        // 書き出しの途中で終了して、ファイルが壊れないように
        if session.isSaving {
            NSSound.beep()
            return .terminateCancel
        }
        guard session.hasChanges else { return .terminateNow }

        BackgroundColorPanel.shared.close()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Discard your edits?")
        alert.addButton(withTitle: String(localized: "Discard")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Keep Editing"))   // Esc でも閉じられる

        if let window = alertWindow, window.isVisible, window.attachedSheet == nil {
            let completion: (NSApplication.ModalResponse) -> Void = { response in
                NSApp.reply(toApplicationShouldTerminate: response == .alertFirstButtonReturn)
            }
            alert.beginSheetModal(for: window, completionHandler: completion)
            return .terminateLater
        }
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}
