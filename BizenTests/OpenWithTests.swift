import AppKit
import Testing
@testable import Bizen

/// 「プログラムから開く」に並べるアプリ
@MainActor
@Suite("Open with")
struct OpenWithTests {
    @Test("表示中の画像を開けるアプリを並べ、いつも使うアプリを先頭にし、Bizen 自身は入れない")
    func applicationsForCurrentImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png")
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        model.open(url: url)

        let apps = model.applicationsForCurrentImage()
        #expect(!apps.isEmpty)   // プレビューなど、PNG を開けるアプリは必ずある
        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: url)
        if let defaultApp, Bundle(url: defaultApp)?.bundleIdentifier != Bundle.main.bundleIdentifier {
            #expect(apps.first == defaultApp)
        }
        let identifiers = apps.compactMap { Bundle(url: $0)?.bundleIdentifier }
        #expect(!identifiers.contains("jp.sprout2000.Bizen"))
        // 同じアプリは 1 つだけ
        #expect(Set(identifiers).count == identifiers.count)
    }

    @Test("並べるアプリは少しの間だけ覚えておき、時間がたったら調べ直す（新しく入れたアプリを反映するため）")
    func applicationsCacheExpires() throws {
        let folder = try TemporaryFolder()
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        model.open(url: try folder.writeImage("a.png"))

        let start = Date()
        let apps = model.applicationsForCurrentImage(now: start)
        // 覚えている一覧を差し替えて、調べ直したかどうかを見分ける
        let fake = [URL(fileURLWithPath: "/Applications/Fake.app")]
        model.openWithApplicationsCache["png"] = (fake, start)
        #expect(model.applicationsForCurrentImage(now: start.addingTimeInterval(1)) == fake)
        let later = start.addingTimeInterval(ViewerModel.openWithCacheLifetime + 1)
        #expect(model.applicationsForCurrentImage(now: later) == apps)
    }

    @Test("画像を開いていなければ、アプリは並べない")
    func noApplicationsWithoutImage() {
        #expect(ViewerModel().applicationsForCurrentImage().isEmpty)
    }

    @Test("Finder の場所が分かる（「プログラムから開く」に Finder を出すため）")
    func finderIsAvailable() throws {
        let finder = try #require(ViewerModel.finderURL)
        #expect(Bundle(url: finder)?.bundleIdentifier == "com.apple.finder")
        #expect(ViewerModel.applicationName(finder) == "Finder")
    }

    @Test("アプリの名前には「.app」を付けない")
    func applicationName() throws {
        let preview = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview"))
        let name = ViewerModel.applicationName(preview)
        #expect(!name.isEmpty)
        #expect(!name.hasSuffix(".app"))
    }

    @Test("メニューに出すアイコンは 16 ポイント")
    func applicationIconSize() throws {
        let preview = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview"))
        #expect(ViewerModel.applicationIcon(preview).size == NSSize(width: 16, height: 16))
    }
}
