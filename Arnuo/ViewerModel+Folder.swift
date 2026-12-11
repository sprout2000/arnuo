import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// フォルダの扱い: 一覧を作る・フォルダを見張って読み直す・名前を変えたファイルを追う・中身を確かめる・
// 見つからない画像や読めない画像を一覧から外す
extension ViewerModel {
    // MARK: - フォルダの一覧

    /// フォルダ内の対応画像（名前順）。フォルダを読めないときは nil
    /// （テストから使えるよう internal にしている）
    nonisolated static func imageFiles(in folder: URL) -> [URL]? {
        listFolder(folder)?.files
    }

    /// フォルダ内の対応画像（名前順）と、それぞれの更新日時。フォルダを読めないときは nil。
    /// 必要な情報は一覧を取るときにまとめて読み、ファイルごとに問い合わせ直さない
    /// （画像の多いフォルダや、ネットワーク上のフォルダでも速く終わるように）
    nonisolated static func listFolder(_ folder: URL) -> FolderListing? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey, .contentModificationDateKey,
                                      .fileIdentifierKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return nil }
        let keySet = Set(keys)
        var entries: [(url: URL, name: String)] = []
        var dates: [URL: Date] = [:]
        var identifiers: [URL: UInt64] = [:]
        for url in urls where supportedExtensions.contains(url.pathExtension.lowercased()) {
            guard let values = try? url.resourceValues(forKeys: keySet),
                  // 「photos.png」のような名前のフォルダは含めない（ファイルだけを対象にする）
                  values.isRegularFile == true,
                  // iCloud Drive などで Mac に実体がないファイルは一覧に入れない
                  values.ubiquitousItemDownloadingStatus != .notDownloaded else { continue }
            entries.append((url, url.lastPathComponent))
            if let date = values.contentModificationDate { dates[url] = date }
            if let identifier = values.fileIdentifier { identifiers[url] = identifier }
        }
        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return FolderListing(files: entries.map(\.url), dates: dates, identifiers: identifiers)
    }

    /// 前の一覧から消え、新しい一覧に増えたファイルのうち、ファイル ID が同じもの（名前を変えたもの）。
    /// 前の URL から新しい URL への対応を返す
    nonisolated static func renamedFiles(from old: [URL], identifiers oldIdentifiers: [URL: UInt64],
                                         to new: [URL], identifiers newIdentifiers: [URL: UInt64]) -> [URL: URL] {
        let oldSet = Set(old), newSet = Set(new)
        var added: [UInt64: URL] = [:]
        for url in new where !oldSet.contains(url) {
            if let identifier = newIdentifiers[url] { added[identifier] = url }
        }
        var renamed: [URL: URL] = [:]
        for url in old where !newSet.contains(url) {
            if let identifier = oldIdentifiers[url], let newURL = added[identifier] { renamed[url] = newURL }
        }
        return renamed
    }


    // MARK: - フォルダの見張り・読み直し・見つからない画像

    /// フォルダの中身が変わったら（追加・削除・移動・名前の変更など）、警告なしで一覧に反映する
    func watchFolder(_ folder: URL) {
        folderWatcher?.cancel()
        folderWatcher = nil
        watchedFolder = folder
        watchedFolderFD = nil
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedFolderFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            // revoke は、フォルダのあるディスクが取り出されたとき
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .revoke], queue: .main)
        // 見張りの知らせはメインキュー（queue: .main）で届くので、メインアクターの上で動いていると示す
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleRefresh() } }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        folderWatcher = source
    }

    /// 見張っているフォルダの名前が変わったり、移動されたりしたときの新しい場所。変わっていなければ nil。
    /// ゴミ箱へ移されたときは、消えたのと同じに扱う（nil）
    func movedFolderLocation() -> URL? {
        guard let fd = watchedFolderFD, let old = watchedFolder else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return nil }
        // 終わりの 0 までを、UTF-8 の文字列として読む
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let path = String(decoding: bytes, as: UTF8.self)
        guard !path.isEmpty, !path.contains("/.Trash/") else { return nil }
        let moved = URL(fileURLWithPath: path, isDirectory: true)
        guard moved.resolvingSymlinksInPath().path != old.resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: moved.path) else { return nil }
        return moved
    }

    /// フォルダの新しい場所に合わせて、一覧の画像の URL と、画像ごとの記録（回転・更新日時など）を付け替える。
    /// 表示中の画像や回した向きは、そのまま引き継ぐ
    func relocateFolder(to folder: URL) {
        // 新しい場所の一覧の URL を使う（あとで一覧を読み直したとき、同じ画像として扱われるように）
        let listed = Self.imageFiles(in: folder) ?? []
        var byName: [String: URL] = [:]
        for url in listed { byName[url.lastPathComponent] = url }
        func moved(_ url: URL) -> URL {
            byName[url.lastPathComponent] ?? folder.appendingPathComponent(url.lastPathComponent)
        }
        func movedKeys<Value>(_ dictionary: [URL: Value]) -> [URL: Value] {
            Dictionary(dictionary.map { (moved($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        }
        watchedFolder = folder
        modificationDates = movedKeys(modificationDates)
        rotations = movedKeys(rotations)
        rejectedFiles = movedKeys(rejectedFiles)
        validatedFiles = movedKeys(validatedFiles)
        fileIdentifiers = movedKeys(fileIdentifiers)
        compareSelection = compareSelection.map(moved)
        files = files.map(moved)   // 並びは変わらないので、index はそのまま
    }

    /// コピー中などは変更の通知が続けて届くので、落ち着いてからまとめて読み直す
    func scheduleRefresh() {
        refreshWork?.cancel()
        // メインキューで動かす（asyncAfter に渡す）ので、メインアクターの上で動いていると示す
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refreshFolder() } }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }


    /// フォルダを読み直して一覧を更新する。表示中の画像はそのまま選んでおく。
    /// 画像の多いフォルダやネットワーク上のフォルダでも画面が止まらないよう、一覧は裏で作る
    func refreshFolder() {
        // フォルダの名前が変わったり、別の場所へ移動されたりしていたら、新しい場所に付け替える
        if let moved = movedFolderLocation() {
            relocateFolder(to: moved)
        }
        guard let folder = watchedFolder else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        Task { [weak self] in
            let listing = await Task.detached(priority: .userInitiated) { ViewerModel.listFolder(folder) }.value
            guard let self, generation == self.refreshGeneration else { return }
            // 読んでいる間に、見張るフォルダが付け替えられていたら、新しい場所で読み直す
            guard self.watchedFolder == folder else {
                if self.watchedFolder != nil { self.scheduleRefresh() }
                return
            }
            self.applyFolderListing(listing)
        }
    }

    /// 読み直したフォルダの一覧を反映する
    func applyFolderListing(_ listing: FolderListing?) {
        guard let listing else {
            // フォルダ自体が消えた（ディスクを取り出したなど）で読めないときは、なくなった画像だけを外す。
            // 1 枚ずつ外すと、そのたびに表示中の画像が隣へ移って、なくなった画像を読みにいくので、まとめて外す
            removeFromList(files.filter { !FileManager.default.fileExists(atPath: $0.path) })
            return
        }
        let listed = listing.files
        let allDates = listing.dates
        // 一覧から外した画像は戻さない。上書きされて更新日時が変わったものだけ、もう一度対象にする
        for (url, date) in rejectedFiles where allDates[url] != date {
            rejectedFiles[url] = nil
        }
        let list = listed.filter { rejectedFiles[$0] == nil }
        let dates = allDates.filter { rejectedFiles[$0.key] == nil }
        // 名前を変えたファイルは、同じ画像として扱う（表示中の画像・比較の対象・回した向きを引き継ぐ）
        let renamed = Self.renamedFiles(from: files, identifiers: fileIdentifiers, to: list, identifiers: listing.identifiers)
        fileIdentifiers = listing.identifiers
        guard list != files || dates != modificationDates else { return }
        modificationDates = dates
        // 一覧が変わったら（上書きを含む）、新しいファイルの中身を裏で確かめる
        defer { validateFilesInBackground() }
        // 上書きだけで、並びが変わっていなければここまで（サムネイルは更新日時の変化で作り直される）
        guard list != files else { return }

        func renamedURL(_ url: URL) -> URL { renamed[url] ?? url }
        func renamedKeys<Value>(_ dictionary: [URL: Value]) -> [URL: Value] {
            Dictionary(dictionary.map { (renamedURL($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        }
        let oldIndex = index
        if !renamed.isEmpty {
            // 一覧を差し替える前に付け替える（一覧にない画像は比較の対象から外れるので）
            compareSelection = compareSelection.map(renamedURL)
            rotations = renamedKeys(rotations)
            validatedFiles = renamedKeys(validatedFiles)
        }
        // 比べていた画像が消えて 1 枚だけ残るなら、比較をやめて、残った画像を表示する
        let current = lastComparedImage(remainingIn: list) ?? currentURL.map(renamedURL)
        files = list
        let remaining = Set(list)
        rotations = rotations.filter { remaining.contains($0.key) }
        if files.count < 2 { stopSlideshow() }
        if list.isEmpty {
            index = nil
            showThumbnails = false
        } else if let current, let i = list.firstIndex(of: current) {
            index = i
        } else {
            // 表示中の画像が消えた場合は、同じ位置（なければ最後）の画像を表示する
            index = min(oldIndex ?? 0, list.count - 1)
        }
    }

    /// 表示する画像を確かめる。ファイルがもうない場合や、中身が読めない場合は、警告して一覧から外す
    func checkCurrentFile() {
        guard let url = currentURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            // フォルダの名前が変わったり、移動されたりしただけなら、新しい場所に付け替える
            // （フォルダの見張りが読み直すより先に、ここで気づくことがある）
            if let moved = movedFolderLocation() {
                relocateFolder(to: moved)
                return
            }
            // 見張っているフォルダごとなくなっていたら（ディスクを取り出したなど）、なくなった画像をまとめて外す。
            // パスを比べる前に確かめる（なくなったパスでは /var と /private/var の違いを解けず、別のフォルダに見えるため）
            if folderWatcher != nil, let watchedFolder, !FileManager.default.fileExists(atPath: watchedFolder.path) {
                applyFolderListing(nil)
                return
            }
            // 見張っているフォルダで消えたファイルは、警告せずに飛ばして、同じ向きの次の画像を表示する
            // （フォルダの見張りが一覧を作り直すより先に、その画像へ移ったとき。スライドショーも止めない）
            // パスは、シンボリックリンクをたどった形で比べる（/var と /private/var のように、
            // 同じフォルダでも書き方が違うことがあるため）
            if folderWatcher != nil, let watchedFolder,
               url.deletingLastPathComponent().resolvingSymlinksInPath().path
                == watchedFolder.resolvingSymlinksInPath().path {
                skipMissingUnlessRenamed(url, in: watchedFolder)
            } else {
                showMissingAlert(for: url)
            }
            return
        }
        // 一覧に入ったあとで iCloud だけに戻された（Mac から実体が消えた）場合
        guard Self.isDownloaded(url) else {
            stopSlideshow()
            removeFromList(url)
            showNotDownloadedAlert(for: url, removedFromList: true)
            return
        }
        // 裏の確認ですでに読めると分かっている（上書きされていない）なら、確かめ直さない
        let modified = modificationDates[url] ?? .distantPast
        if validatedFiles[url] == modified { return }
        // ネットワーク上のフォルダなどで画面が止まらないよう、中身の確認は裏で行う
        // ImageIO の内部の処理（.default）を待つことがあるので、優先度の逆転にならないよう .default に固定する
        // （.enforceQoS がないと、頼んだメインスレッドの高い優先度が引き継がれてしまう）
        Task { [weak self] in
            let readable = await Task.detached(priority: .medium) { ViewerModel.isReadableImage(url) }.value
            guard let self, self.files.contains(url) else { return }
            if readable {
                self.validatedFiles[url] = modified
                return
            }
            // 確認している間に別の画像へ移っていたら、警告は出さずに一覧から外す
            let isCurrent = self.currentURL == url
            if isCurrent { self.stopSlideshow() }
            self.reject(url)
            if isCurrent { self.showUnreadableAlert(for: url, removedFromList: true) }
        }
    }

    /// 消えたファイルを一覧から外して飛ばす。「前へ」で移ってきたときは、さらに前の画像を表示する
    /// 一覧が変わって、比べていた画像が 1 枚しか残らなくなるなら、その画像（比較をやめて、この画像を表示する）。
    /// チェックを外して 1 枚だけ残ったときと同じにする
    func lastComparedImage(remainingIn list: [URL]) -> URL? {
        guard isComparing else { return nil }
        let remaining = compareSelection.filter(list.contains)
        return remaining.count == 1 ? remaining[0] : nil
    }

    /// 表示中の画像がなくなっていたとき、名前を変えただけかをフォルダを読み直して確かめる。
    /// 名前を変えただけなら新しい名前で表示し続け、そうでなければ飛ばして次の画像を表示する
    func skipMissingUnlessRenamed(_ url: URL, in folder: URL) {
        // フォルダごとなくなっていたら（ディスクを取り出したなど）、なくなった画像をまとめて外す。
        // 1 枚ずつ飛ばすと、飛んだ先の画像もなくなっていて、全部の画像を順に読みにいってしまう
        guard FileManager.default.fileExists(atPath: folder.path) else {
            applyFolderListing(nil)
            return
        }
        // ファイル ID が分からなければ確かめようがないので、すぐに飛ばす
        guard let identifier = fileIdentifiers[url] else {
            skipMissing(url)
            return
        }
        Task { [weak self] in
            let listing = await Task.detached(priority: .userInitiated) { ViewerModel.listFolder(folder) }.value
            // 確かめている間に別の画像へ移ったり、フォルダが変わったりしていたら、何もしない
            guard let self, self.currentURL == url, self.watchedFolder == folder,
                  !FileManager.default.fileExists(atPath: url.path) else { return }
            if let listing, listing.identifiers.values.contains(identifier) {
                self.applyFolderListing(listing)   // 名前を変えた画像として引き継ぐ
            } else if listing == nil {
                self.applyFolderListing(nil)       // フォルダが読めない。なくなった画像をまとめて外す
            } else {
                self.skipMissing(url)
            }
        }
    }

    func skipMissing(_ url: URL) {
        guard let removed = files.firstIndex(of: url) else { return }
        removeFromList(url)
        if lastStepDirection < 0, !files.isEmpty {
            index = max(0, removed - 1)
        }
    }

    func showMissingAlert(for url: URL) {
        stopSlideshow()   // 警告が次々に出ないよう、スライドショーは止める
        removeFromList(url)
        showWarning(String(localized: "“\(url.lastPathComponent)” can’t be found."),
                    informativeText: String(localized: "The file may have been moved, renamed, or deleted. The image has been removed from the list."))
    }

    /// 中身が画像として読めないことを警告する
    func showUnreadableAlert(for url: URL, removedFromList: Bool) {
        showWarning(String(localized: "“\(url.lastPathComponent)” can’t be opened."),
                    informativeText: removedFromList
                        ? String(localized: "The file may be damaged, or it may not be an image. The image has been removed from the list.")
                        : String(localized: "The file may be damaged, or it may not be an image."))
    }

    /// Mac に実体がない（ダウンロードされていない）ことを警告する
    func showNotDownloadedAlert(for url: URL, removedFromList: Bool) {
        showWarning(String(localized: "“\(url.lastPathComponent)” can’t be opened because it isn’t downloaded to this Mac."),
                    informativeText: removedFromList
                        ? String(localized: "Download it in the Finder, then open it again. The image has been removed from the list.")
                        : String(localized: "Download it in the Finder, then open it again."))
    }

    /// Mac に実体があるか。iCloud Drive などのファイルで、ダウンロードされていなければ false
    /// （ファイルの中身は読まないので、確かめてもダウンロードは始まらない）
    nonisolated static func isDownloaded(_ url: URL) -> Bool {
        // URL は読み取った値を覚えているので、最新の状態を読み直す
        var url = url
        url.removeAllCachedResourceValues()
        guard let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
            .ubiquitousItemDownloadingStatus else { return true }   // iCloud のファイルではない
        return status != .notDownloaded
    }

    // MARK: - 中身の確認（ImageIO）


    /// 一覧の画像の中身を裏で少しずつ確かめ、読めないものを一覧から外す（警告は出さない）
    func validateFilesInBackground() {
        validationGeneration += 1
        let generation = validationGeneration
        let dates = modificationDates
        let targets = files.filter { validatedFiles[$0] != (dates[$0] ?? .distantPast) }
        guard !targets.isEmpty else { return }

        // 裏の確認は急がないので .utility に固定する（頼んだメインスレッドの優先度を引き継がないように）
        Task { [weak self] in
            let batchSize = 20
            for start in stride(from: 0, to: targets.count, by: batchSize) {
                // 新しい確認が始まっていたら、ここで打ち切る
                guard let model = self, generation == model.validationGeneration else { return }
                _ = model

                let batch = Array(targets[start..<min(start + batchSize, targets.count)])
                let results = await Task.detached(priority: .utility) {
                    batch.map { ($0, ViewerModel.isReadableImage($0)) }
                }.value
                guard let self, generation == self.validationGeneration else { return }
                for (url, readable) in results {
                    if readable {
                        self.validatedFiles[url] = dates[url] ?? .distantPast
                    } else if !FileManager.default.fileExists(atPath: url.path) {
                        // 読めなかったのではなく、なくなっていた（名前を変えた・消した）。
                        // 名前を変えただけなら同じ画像として引き継ぐので、ここでは外さず、フォルダの読み直しに任せる
                        continue
                    } else if url != self.currentURL {
                        // 表示中の画像は、表示の前の確認（警告あり）に任せる
                        self.reject(url)
                    }
                }
            }
        }
    }

    /// ImageIO で実際に読める画像か。ファイル全体ではなく、先頭部分だけを読んで形式を見分ける
    nonisolated static func isReadableImage(_ url: URL) -> Bool {
        // 確認の途中で Mac から実体が消えたファイルは、読むとダウンロードが始まるので確かめない
        // （一覧からは、表示の前の確認で外れる）
        if let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
            .ubiquitousItemDownloadingStatus, status == .notDownloaded {
            return true
        }
        // SVG は ImageIO で扱えないので、先頭部分に <svg があるかで見分ける
        if url.pathExtension.lowercased() == "svg" {
            return isSVG(url)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) != nil,
              CGImageSourceGetCount(source) > 0 else { return false }
        return true
    }

    /// ファイルは残ったまま一覧から外す画像を覚えておき、一覧から外す
    func reject(_ url: URL) {
        rejectedFiles[url] = modificationDates[url] ?? Self.modificationDates(of: [url])[url] ?? .distantPast
        removeFromList(url)
    }

    /// SVG ファイルか。長いコメントや DOCTYPE が先頭にあっても見つけられるよう 64KB まで読み、
    /// UTF-16 で保存されたもの（先頭に BOM があるもの）にも対応する
    nonisolated private static func isSVG(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64 * 1024), !head.isEmpty else { return false }
        let text: String
        let isLittleEndian = head.starts(with: [0xFF, 0xFE])
        if isLittleEndian || head.starts(with: [0xFE, 0xFF]) {
            // UTF-16 は 2 バイトずつ組み合わせて文字にする（LE は下位バイトが先、BE は上位バイトが先）
            let body = Array(head.dropFirst(2))
            let units = stride(from: 0, to: body.count - 1, by: 2).map { i -> UInt16 in
                isLittleEndian ? UInt16(body[i]) | UInt16(body[i + 1]) << 8
                               : UInt16(body[i]) << 8 | UInt16(body[i + 1])
            }
            text = String(decoding: units, as: UTF16.self)
        } else {
            text = String(decoding: head, as: UTF8.self)
        }
        return text.range(of: "<svg", options: .caseInsensitive) != nil
    }

    /// 画像を一覧（サムネイル一覧と前後の移動先）から外し、表示中の画像を選び直す
    /// （テストから使えるよう internal にしている）
    /// 何枚かをまとめて一覧から外す。表示中の画像が外れたら、1 枚ずつ外したときと同じ位置の画像を表示する
    func removeFromList(_ urls: [URL]) {
        let gone = Set(urls)
        guard !gone.isEmpty else { return }
        if gone.count == 1, let url = gone.first {
            removeFromList(url)
            return
        }
        for url in gone {
            rotations[url] = nil
            modificationDates[url] = nil
            validatedFiles[url] = nil
        }
        let remaining = files.filter { !gone.contains($0) }
        guard remaining.count != files.count else { return }
        let current = currentURL
        // 表示中の画像より前で外れた枚数（表示中の画像が外れたときに、同じ位置を求めるため）
        let goneBefore = index.map { files.prefix($0).filter(gone.contains).count } ?? 0
        let oldIndex = index
        // 比べていた画像が外れて 1 枚だけ残るなら、比較をやめて、残った画像を表示する
        let lastCompared = lastComparedImage(remainingIn: remaining)
        files = remaining
        if files.count < 2 { stopSlideshow() }
        if files.isEmpty {
            index = nil
            showThumbnails = false
        } else if let lastCompared {
            index = files.firstIndex(of: lastCompared)
        } else if let current, let i = files.firstIndex(of: current) {
            index = i
        } else if let oldIndex {
            index = min(oldIndex - goneBefore, files.count - 1)
        }
    }

    func removeFromList(_ url: URL) {
        rotations[url] = nil
        modificationDates[url] = nil
        validatedFiles[url] = nil
        guard let removed = files.firstIndex(of: url) else { return }
        // 比べていた画像が外れて 1 枚だけ残るなら、比較をやめて、残った画像を表示する
        if let remaining = lastComparedImage(remainingIn: files.filter { $0 != url }) {
            files.remove(at: removed)
            index = files.firstIndex(of: remaining)
            return
        }
        files.remove(at: removed)
        if files.count < 2 { stopSlideshow() }
        if files.isEmpty {
            index = nil
            showThumbnails = false
        } else if let current = index {
            index = min(current > removed ? current - 1 : current, files.count - 1)
        }
    }
}
