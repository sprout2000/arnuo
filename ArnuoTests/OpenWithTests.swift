import AppKit
import Testing
@testable import Arnuo

/// The apps listed in Open With
@MainActor
@Suite("Open with")
struct OpenWithTests {
    @Test("Lists the apps that can open the current image, with the default app first and without Arnuo itself")
    func applicationsForCurrentImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png")
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        model.open(url: url)

        let apps = model.applicationsForCurrentImage()
        #expect(!apps.isEmpty)   // There's always an app that can open PNG, such as Preview
        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: url)
        if let defaultApp, Bundle(url: defaultApp)?.bundleIdentifier != Bundle.main.bundleIdentifier {
            #expect(apps.first == defaultApp)
        }
        let identifiers = apps.compactMap { Bundle(url: $0)?.bundleIdentifier }
        #expect(!identifiers.contains("jp.sprout2000.Arnuo"))
        // Each app appears only once
        #expect(Set(identifiers).count == identifiers.count)
    }

    @Test("The listed apps are remembered briefly and looked up again after a while (to include newly installed apps)")
    func applicationsCacheExpires() throws {
        let folder = try TemporaryFolder()
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        model.open(url: try folder.writeImage("a.png"))

        let start = Date()
        let apps = model.applicationsForCurrentImage(now: start)
        // Replace the remembered list to tell whether it was looked up again
        let fake = [URL(fileURLWithPath: "/Applications/Fake.app")]
        model.openWithApplicationsCache["png"] = (fake, start)
        #expect(model.applicationsForCurrentImage(now: start.addingTimeInterval(1)) == fake)
        let later = start.addingTimeInterval(ViewerModel.openWithCacheLifetime + 1)
        #expect(model.applicationsForCurrentImage(now: later) == apps)
    }

    @Test("Without an open image, no apps are listed")
    func noApplicationsWithoutImage() {
        #expect(ViewerModel().applicationsForCurrentImage().isEmpty)
    }

    @Test("Finder's location is known (to show Finder in Open With)")
    func finderIsAvailable() throws {
        let finder = try #require(ViewerModel.finderURL)
        #expect(Bundle(url: finder)?.bundleIdentifier == "com.apple.finder")
        #expect(ViewerModel.applicationName(finder) == "Finder")
    }

    @Test("App names don't include .app")
    func applicationName() throws {
        let preview = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview"))
        let name = ViewerModel.applicationName(preview)
        #expect(!name.isEmpty)
        #expect(!name.hasSuffix(".app"))
    }

    @Test("Menu icons are 16 points")
    func applicationIconSize() throws {
        let preview = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview"))
        #expect(ViewerModel.applicationIcon(preview).size == NSSize(width: 16, height: 16))
    }
}
