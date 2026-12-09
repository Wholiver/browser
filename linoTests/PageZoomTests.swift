import Foundation
import SwiftData
@testable import Lino
import Testing

@Suite(.serialized)
struct PageZoomTests {
    @Test func stepsAndClampsPageZoomWithStandardLevels() {
        #expect(BrowserPage.clampPageZoom(0.1) == 0.25)
        #expect(BrowserPage.clampPageZoom(5.0) == 4.0)
        #expect(BrowserPage.clampPageZoom(1.254) == 1.25)

        #expect(BrowserPage.nextZoomIn(from: 1.0) == 1.10)
        #expect(BrowserPage.nextZoomIn(from: 1.10) == 1.25)
        #expect(BrowserPage.nextZoomIn(from: 4.0) == 4.0)

        #expect(BrowserPage.nextZoomOut(from: 1.0) == 0.90)
        #expect(BrowserPage.nextZoomOut(from: 0.90) == 0.80)
        #expect(BrowserPage.nextZoomOut(from: 0.25) == 0.25)
    }

    @Test @MainActor func disablesOpticalMagnificationByDefaultToAvoidMapPinchConflict() throws {
        let settings = SettingsStore.shared
        let originalPinchSetting = settings.pinchToZoomPageEnabled
        settings.pinchToZoomPageEnabled = false
        defer { settings.pinchToZoomPageEnabled = originalPinchSetting }

        let profile = BrowserEngine.shared.makeProfile(identifier: UUID(), isPrivate: true)
        let page = BrowserPage(
            profile: profile,
            configuration: BrowserPageConfiguration.linoDefault(
                userScripts: [],
                privacySettings: SpacePrivacySettings(),
                environmentSettings: SpaceEnvironmentSettings()
            ),
            delegate: nil
        )
        defer { page.teardown() }

        #expect(page.allowsMagnification == false)
        #expect(page.magnification == 1.0)

        // Enabling magnification and disabling it again must reset optical magnification back to 1.0
        page.setAllowsMagnification(true)
        #expect(page.allowsMagnification == true)
        page.setAllowsMagnification(false)
        #expect(page.allowsMagnification == false)
        #expect(page.magnification == 1.0)
    }

    @Test @MainActor func persistsPerHostZoomAndSyncsTabAndBrowserPage() throws {
        let settings = SettingsStore.shared
        let host = "zoom-test-\(UUID().uuidString.lowercased()).example.com"
        let testURL = try #require(URL(string: "https://\(host)/map"))
        defer { settings.setSiteZoomLevel(1.0, for: testURL) }

        #expect(settings.siteZoomLevel(for: testURL) == 1.0)

        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)
        let tab = Tab(
            url: testURL,
            title: "Zoom Test",
            container: container,
            order: 0,
            tabManager: tabManager,
            isPrivate: false
        )

        let profile = BrowserEngine.shared.makeProfile(identifier: UUID(), isPrivate: true)
        let page = BrowserPage(
            profile: profile,
            configuration: BrowserPageConfiguration.linoDefault(
                userScripts: [],
                privacySettings: SpacePrivacySettings(),
                environmentSettings: SpaceEnvironmentSettings()
            ),
            delegate: nil
        )
        defer { page.teardown() }
        tab.browserPage = page

        tab.zoomIn()
        #expect(tab.pageZoom == 1.10)
        #expect(page.pageZoom == 1.10)
        #expect(settings.siteZoomLevel(for: testURL) == 1.10)

        tab.setPageZoom(1.25)
        #expect(tab.pageZoom == 1.25)
        #expect(page.pageZoom == 1.25)
        #expect(settings.siteZoomLevel(for: testURL) == 1.25)

        tab.resetPageZoom()
        #expect(tab.pageZoom == 1.0)
        #expect(page.pageZoom == 1.0)
        #expect(settings.siteZoomLevels[host] == nil)
    }
}
