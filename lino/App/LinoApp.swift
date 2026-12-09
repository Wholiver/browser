import AppKit
import Foundation
import SwiftData
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    private var pendingIncomingURLs: [URL] = []
    private var hasRegisteredBrowserWindow = false

    func registerBrowserWindow(_ window: NSWindow) {
        hasRegisteredBrowserWindow = true
        guard !pendingIncomingURLs.isEmpty else { return }
        let urls = pendingIncomingURLs
        pendingIncomingURLs.removeAll()
        for url in urls {
            let userInfo: [AnyHashable: Any] = ["url": url]
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .openURL, object: window, userInfo: userInfo)
            }
        }
    }

    private func isAuxiliaryWindow(_ window: NSWindow) -> Bool {
        let auxiliaryTitles = [
            "Settings", "Passwords", "Welcome",
            L10n.string("Settings"), L10n.string("Passwords"), L10n.string("Welcome")
        ]
        if auxiliaryTitles.contains(window.title) {
            return true
        }
        // Web Inspector / DevTools windows must not intercept Cmd+Q / .quitRequested.
        if window.title.hasPrefix("DevTools") || window.title.hasPrefix("Web Inspector") {
            return true
        }
        return false
    }

    private func isBrowserWindow(_ window: NSWindow) -> Bool {
        !isAuxiliaryWindow(window) && window.canBecomeMain && !window.isExcludedFromWindowsMenu
    }

    private func preferredBrowserWindow() -> NSWindow? {
        if let key = NSApp.keyWindow, isBrowserWindow(key), key.isVisible { return key }
        if let visible = NSApp.windows.first(where: { $0.isVisible && isBrowserWindow($0) }) { return visible }
        if let miniaturized = NSApp.windows.first(where: { $0.isMiniaturized && isBrowserWindow($0) }) { return miniaturized }
        return nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Disable automatic window tabbing for all NSWindow instances
        NSWindow.allowsAutomaticWindowTabbing = false
        AppSupportMigrator.migrateIfNeeded()
        AppearanceManager.shared.updateAppearance()
        BrowserEngine.shared.initializeIfNeeded()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            AdBlockEngine.shared.prewarm()
            AgentBridgeServer.shared.startIfEnabled()
            presentInitialWindowIfNeeded()
        }
        #if DEBUG
            Bundle(path: "/Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle")?.load()
            Bundle(path: "/Applications/InjectionIII.app/Contents/Resources/macOSSwiftUISupport.bundle")?.load()
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        AgentBridgeServer.shared.stop()
        // Release WKWebViews before process exit so com.apple.WebKit.* helpers
        // (WebContent / GPU / Networking) and sing-box don't linger as orphans.
        WindowServicesHost.teardownAllWindowsForTermination()
        SingBoxManager.shared.stopAll()
        BrowserEngine.shared.shutdown()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let targetWindow = preferredBrowserWindow() else {
            return .terminateNow
        }
        NotificationCenter.default.post(name: .quitRequested, object: targetWindow)
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        handleIncomingURLs(urls)
    }

    @discardableResult
    private func openNewBrowserWindow() -> NSWindow {
        WindowFactory.makeMainWindow(
            rootView: LinoRoot()
                .frame(minWidth: 500, minHeight: 360)
                .environmentObject(DefaultBrowserManager.shared)
        )
    }

    @MainActor
    private func presentInitialWindowIfNeeded() {
        guard !OnboardingWindowController.shared.isVisible else { return }
        if !pendingIncomingURLs.isEmpty {
            if preferredBrowserWindow() == nil {
                openNewBrowserWindow()
            }
            return
        }
        if OnboardingManager.shared.shouldShowOnFirstLaunch() {
            // Dismiss any SwiftUI-restored browser window so first-launch onboarding stands alone.
            for win in NSApp.windows where isBrowserWindow(win) {
                win.close()
            }
            OnboardingWindowController.shared.show(mode: .firstLaunch) { [weak self] preferredContainerID in
                self?.openBrowserWindowAfterOnboarding(preferredContainerId: preferredContainerID)
            }
        } else if preferredBrowserWindow() == nil {
            openNewBrowserWindow()
        }
    }

    @MainActor
    func openBrowserWindowAfterOnboarding(preferredContainerId: UUID?) {
        if let existing = preferredBrowserWindow() {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            openNewBrowserWindow()
        }

        if let preferredContainerId {
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: .browserDataDidImport,
                    object: nil,
                    userInfo: ["preferredContainerId": preferredContainerId]
                )
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let browser = preferredBrowserWindow() {
            if browser.isMiniaturized {
                browser.deminiaturize(nil)
            }
            browser.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return false
        }
        if OnboardingWindowController.shared.isVisible {
            OnboardingWindowController.shared.bringToFront()
            return false
        }
        openNewBrowserWindow()
        return false
    }

    func getWindow() -> NSWindow? {
        if let browser = preferredBrowserWindow() {
            browser.makeKeyAndOrderFront(nil)
            return browser
        }
        return openNewBrowserWindow()
    }

    func handleIncomingURLs(_ urls: [URL]) {
        guard hasRegisteredBrowserWindow, let window = preferredBrowserWindow() else {
            pendingIncomingURLs.append(contentsOf: urls)
            if preferredBrowserWindow() == nil {
                openNewBrowserWindow()
            }
            return
        }
        window.makeKeyAndOrderFront(nil)
        for url in urls {
            let userInfo: [AnyHashable: Any] = ["url": url]
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .openURL, object: window, userInfo: userInfo)
            }
        }
    }
}

func deleteSwiftDataStore(_ loc: String) {
    let fileManager = FileManager.default
    let linoDir = AppSupportMigrator.migrateIfNeeded()
    let storeURL = linoDir.appending(path: loc)
    let shmURL = URL(fileURLWithPath: storeURL.path + "-shm")
    let walURL = URL(fileURLWithPath: storeURL.path + "-wal")
    try? fileManager.removeItem(at: storeURL)
    try? fileManager.removeItem(at: shmURL)
    try? fileManager.removeItem(at: walURL)
}

class AppState: ObservableObject {
    @Published var showLauncher: Bool = false
    @Published var launcherSearchText: String = ""
    @Published var showFinderIn: UUID?
    @Published var isFloatingTabSwitchVisible: Bool = false
    @Published var isFullscreen: Bool = false
    @Published var isURLBarEditing: Bool = false
}

private enum SharedSettingsModelContainer {
    static let shared: ModelContainer? = try? ModelConfiguration.createLinoContainer(isPrivate: false)
}

@main
struct LinoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup(id: "normal") {
            LinoRoot()
                .frame(minWidth: 500, minHeight: 360)
                .environmentObject(DefaultBrowserManager.shared)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])

        WindowGroup("Private", id: "private") {
            LinoRoot(isPrivate: true)
                .frame(minWidth: 500, minHeight: 360)
                .environmentObject(DefaultBrowserManager.shared)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: [])

        WindowGroup("Settings", id: "settings") {
            if let sharedModelContainer = SharedSettingsModelContainer.shared {
                SettingsWindowRoot()
                    .environmentObject(AppearanceManager.shared)
                    .environmentObject(UpdateService.shared)
                    .environmentObject(DefaultBrowserManager.shared)
                    .modelContainer(sharedModelContainer)
            } else {
                // Fallback UI when SwiftData is completely broken
                VStack {
                    Text("Settings Unavailable")
                        .font(.title)
                }
                .padding()
                .frame(width: 400, height: 300)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: 980, height: 640)
        .commands { LinoCommands() }
    }
}
