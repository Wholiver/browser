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
        let auxiliaryTitles = ["Settings", "Passwords", L10n.string("Settings"), L10n.string("Passwords")]
        if auxiliaryTitles.contains(window.title) {
            return true
        }
        // CEF DevTools windows must not intercept Cmd+Q / .quitRequested.
        if window.title.hasPrefix("DevTools") {
            return true
        }
        return false
    }

    private func isBrowserWindow(_ window: NSWindow) -> Bool {
        !isAuxiliaryWindow(window) && window.canBecomeMain && !window.isExcludedFromWindowsMenu
    }

    private func preferredBrowserWindow() -> NSWindow? {
        if let key = NSApp.keyWindow, isBrowserWindow(key) { return key }
        if let visible = NSApp.windows.first(where: { $0.isVisible && isBrowserWindow($0) }) { return visible }
        return NSApp.windows.first(where: { isBrowserWindow($0) })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Disable automatic window tabbing for all NSWindow instances
        NSWindow.allowsAutomaticWindowTabbing = false
        AppearanceManager.shared.updateAppearance()
        BrowserEngine.shared.initializeIfNeeded()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            AgentBridgeServer.shared.startIfEnabled()
        }
        #if DEBUG
            Bundle(path: "/Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle")?.load()
            Bundle(path: "/Applications/InjectionIII.app/Contents/Resources/macOSSwiftUISupport.bundle")?.load()
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        AgentBridgeServer.shared.stop()
        BrowserEngine.shared.shutdown()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if ExtensionManagerService.isRelaunching {
            return .terminateNow
        }
        guard let targetWindow = preferredBrowserWindow() else {
            return .terminateNow
        }
        NotificationCenter.default.post(name: .quitRequested, object: targetWindow)
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        handleIncomingURLs(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let browser = preferredBrowserWindow() {
            browser.makeKeyAndOrderFront(nil)
            return false
        }
        _ = WindowFactory.makeMainWindow(rootView: VellumRoot())
        return false
    }

    func getWindow() -> NSWindow? {
        if let browser = preferredBrowserWindow() {
            browser.makeKeyAndOrderFront(nil)
            return browser
        }
        return WindowFactory.makeMainWindow(rootView: VellumRoot())
    }

    func handleIncomingURLs(_ urls: [URL]) {
        guard hasRegisteredBrowserWindow, let window = preferredBrowserWindow() else {
            pendingIncomingURLs.append(contentsOf: urls)
            if preferredBrowserWindow() == nil {
                _ = WindowFactory.makeMainWindow(rootView: VellumRoot())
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
    let vellumDir = URL.applicationSupportDirectory.appending(path: "Vellum", directoryHint: .isDirectory)
    let storeURL = vellumDir.appending(path: loc)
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
    static let shared: ModelContainer? = try? ModelConfiguration.createVellumContainer(isPrivate: false)
}

@main
struct VellumApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup(id: "normal") {
            VellumRoot()
                .frame(minWidth: 500, minHeight: 360)
                .environmentObject(DefaultBrowserManager.shared)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: [])

        WindowGroup("Private", id: "private") {
            VellumRoot(isPrivate: true)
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
        .commands { VellumCommands() }
    }
}
