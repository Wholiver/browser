import Foundation
#if DEBUG && canImport(Inject)
import Inject
#endif
import SwiftData
import SwiftUI

final class PrivacyMode: ObservableObject {
    @Published var isPrivate: Bool

    init(isPrivate: Bool) {
        self.isPrivate = isPrivate
    }
}

/// Holds window-scoped services with zero `@Published` properties so `LinoRoot.body`
/// never re-evaluates while individual AppKit panes observe only what they need.
@MainActor
final class WindowServicesHost: ObservableObject {
    private static let liveHosts = NSHashTable<WindowServicesHost>.weakObjects()

    let appState = AppState()
    let keyModifierListener = KeyModifierListener()
    let updateService = UpdateService.shared
    let mediaController: MediaController
    let tabManager: TabManager
    let historyManager: HistoryManager
    let downloadManager: DownloadManager
    let privacyMode: PrivacyMode
    let sidebarManager = SidebarManager()
    let toolbarManager = ToolbarManager()
    let dialogManager = DialogManager()
    let tabContext: ModelContext
    let historyContext: ModelContext
    let downloadContext: ModelContext

    weak var window: NSWindow?
    private var notificationTokens: [NSObjectProtocol] = []
    private var keyHandlerIDs: [UUID] = []
    private var isRegistered = false

    /// Tears down every live WKWebView across windows so WebKit helpers exit with the app.
    static func teardownAllWindowsForTermination() {
        for host in liveHosts.allObjects {
            host.tabManager.teardownAllLiveWebViews()
        }
    }

    init(isPrivate: Bool) {
        self.privacyMode = PrivacyMode(isPrivate: isPrivate)

        let container: ModelContainer
        let modelContext: ModelContext
        do {
            container = try ModelConfiguration.createLinoContainer(isPrivate: isPrivate)
            modelContext = ModelContext(container)
        } catch {
            deleteSwiftDataStore("LinoData.sqlite")
            fatalError("Failed to initialize ModelContainer: \(error)")
        }

        self.tabContext = modelContext
        self.downloadContext = modelContext
        self.historyContext = modelContext

        self.historyManager = HistoryManager(
            modelContainer: container,
            modelContext: modelContext
        )
        let media = MediaController()
        self.mediaController = media
        self.tabManager = TabManager(
            modelContainer: container,
            modelContext: modelContext,
            mediaController: media
        )
        self.downloadManager = DownloadManager(
            modelContainer: container,
            modelContext: modelContext
        )
        self.tabManager.defaultHistoryManager = self.historyManager
        self.tabManager.defaultDownloadManager = self.downloadManager
        Self.liveHosts.add(self)
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        keyModifierListener.stop()
    }

    func registerHandlers() {
        guard !isRegistered else { return }
        isRegistered = true
        let windowProvider: () -> NSWindow? = { [weak self] in self?.window }

        // Dialog keyboard shortcuts (highest priority — checked first)
        keyHandlerIDs.append(keyModifierListener.registerKeyDownHandler { [weak self] event in
            guard let self, event.window === self.window else { return false }
            // Escape: dismiss top dialog
            if event.keyCode == 53, !self.dialogManager.dialogs.isEmpty {
                DispatchQueue.main.async { self.dialogManager.dismissTop() }
                return true
            }
            // Return: confirm top dialog (only if it carries a confirm action)
            if event.keyCode == 36, let onConfirm = self.dialogManager.dialogs.last?.onConfirm {
                DispatchQueue.main.async {
                    onConfirm()
                    self.dialogManager.dismissTop()
                }
                return true
            }
            return false
        })

        keyHandlerIDs.append(keyModifierListener.registerKeyDownHandler { [weak self] event in
            guard let self,
                  event.window === self.window,
                  !self.appState.isFloatingTabSwitchVisible
            else { return false }
            if event.keyCode == 48, event.modifierFlags.contains(.control) {
                DispatchQueue.main.async {
                    self.appState.isFloatingTabSwitchVisible = true
                }
                return true
            }
            return false
        })

        func observe(_ name: Notification.Name, handler: @escaping (Notification) -> Void) {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: handler)
            notificationTokens.append(token)
        }

        // Cmd+Q quit confirmation
        observe(.quitRequested) { [weak self] note in
            guard let self else { return }
            let win = windowProvider()
            guard note.object as? NSWindow === win ?? NSApp.keyWindow else { return }
            guard win != nil else {
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            self.dialogManager.confirm(
                title: "Quit Lino?",
                message: "Are you sure you want to quit?",
                iconImage: Image("LinoColorLogo"),
                confirmLabel: "Quit",
                variant: .destructive,
                onConfirm: { NSApp.reply(toApplicationShouldTerminate: true) },
                onCancel: { NSApp.reply(toApplicationShouldTerminate: false) }
            )
        }

        observe(.showLauncher) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                if self.tabManager.activeTab != nil {
                    self.appState.showLauncher.toggle()
                }
            }
        }
        observe(.closeActiveTab) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                self.tabManager.closeActiveTab()
            }
        }
        observe(.restoreLastTab) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                self.tabManager.restoreLastTab()
            }
        }
        observe(.findInPage) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                if let activeTab = self.tabManager.activeTab { self.appState.showFinderIn = activeTab.id }
            }
        }
        observe(.toggleFullURL) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.toolbarManager.showFullURL.toggle()
        }
        observe(.toggleToolbar) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                self.toolbarManager.isToolbarHidden.toggle()
            }
        }
        observe(.reloadPage) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                self.tabManager.activeTab?.reload()
            }
        }
        observe(.goBack) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                self.tabManager.activeTab?.goBack()
            }
        }
        observe(.goForward) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                self.tabManager.activeTab?.goForward()
            }
        }
        observe(.togglePinTab) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                if let tab = self.tabManager.activeTab { self.tabManager.togglePinTab(tab) }
            }
        }
        observe(.nextTab) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.appState.isFloatingTabSwitchVisible = true
        }
        observe(.previousTab) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.appState.isFloatingTabSwitchVisible = true
        }
        observe(.setAppearance) { note in
            guard note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            if let raw = note.userInfo?["appearance"] as? String,
               let mode = AppAppearance(rawValue: raw)
            {
                AppearanceManager.shared.appearance = mode
            }
        }
        observe(.checkForUpdates) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.updateService.checkForUpdates()
        }
        observe(.selectTabAtIndex) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                if let index = note.userInfo?["index"] as? Int {
                    self.tabManager.selectTabAtIndex(index)
                }
            }
        }
        observe(.openURL) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let targetWindow = windowProvider() ?? NSApp.keyWindow
                if let sender = note.object as? NSWindow {
                    guard sender === targetWindow else { return }
                } else {
                    guard NSApp.keyWindow === targetWindow else { return }
                }
                guard let url = note.userInfo?["url"] as? URL else { return }
                self.tabManager.openTab(
                    url: url,
                    historyManager: self.historyManager,
                    downloadManager: self.downloadManager,
                    focusAfterOpening: true,
                    isPrivate: self.privacyMode.isPrivate
                )
            }
        }
        observe(.spacePrivacySettingsChanged) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, let containerId = note.userInfo?["containerId"] as? UUID else { return }
                let reloadTabs = (note.userInfo?["reloadTabs"] as? Bool) ?? false
                self.tabManager.refreshPrivacySettings(for: containerId, reloadTabs: reloadTabs)
            }
        }
        observe(.adBlockRulesDidUpdate) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tabManager.refreshAllPrivacySettings(reloadTabs: false)
            }
        }
        observe(.spaceEnvironmentSettingsChanged) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, let containerId = note.userInfo?["containerId"] as? UUID else { return }
                let reloadTabs = (note.userInfo?["reloadTabs"] as? Bool) ?? false
                self.tabManager.refreshPrivacySettings(for: containerId, reloadTabs: reloadTabs)
            }
        }
        observe(.webInspectorSettingChanged) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let enabled = (note.userInfo?["enabled"] as? Bool) ?? SettingsStore.shared.webInspectorEnabled
                self.tabManager.updateInspectableDebuggingOnLiveTabs(enabled)
            }
        }
        observe(.clearCacheAndReload) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                if let activeTab = self.tabManager.activeTab {
                    let host = activeTab.url.host ?? ""
                    let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                    PrivacyService.clearCacheForHost(
                        for: domain,
                        container: activeTab.container
                    ) {
                        DispatchQueue.main.async {
                            activeTab.reload()
                            ToastManager.shared.show("Cache cleared for \(domain)", icon: .system("trash"))
                        }
                    }
                }
            }
        }
        observe(.clearCookiesAndReload) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                if let activeTab = self.tabManager.activeTab {
                    let host = activeTab.url.host ?? ""
                    let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                    PrivacyService.clearCookiesForHost(
                        for: domain,
                        container: activeTab.container
                    ) {
                        DispatchQueue.main.async {
                            activeTab.reload()
                            ToastManager.shared.show("Cookies cleared for \(domain)", icon: .system("trash"))
                        }
                    }
                }
            }
        }
        observe(.openDevTools) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                self.tabManager.activeTab?.browserPage?.openDevTools()
            }
        }
        observe(.zoomIn) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                self.tabManager.activeTab?.zoomIn()
            }
        }
        observe(.zoomOut) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                self.tabManager.activeTab?.zoomOut()
            }
        }
        observe(.zoomReset) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                self.tabManager.activeTab?.resetPageZoom()
            }
        }
        observe(.browserDataDidImport) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let preferredContainerId = note.userInfo?["preferredContainerId"] as? UUID
                self.tabManager.reloadImportedContainers(selecting: preferredContainerId)
            }
        }
    }

    func unregisterHandlers() {
        guard isRegistered else { return }
        isRegistered = false
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
        for id in keyHandlerIDs {
            keyModifierListener.removeKeyDownHandler(id)
        }
        keyHandlerIDs.removeAll()
        tabManager.teardownAllLiveWebViews()
        if privacyMode.isPrivate {
            for container in tabManager.fetchContainers() {
                BrowserEngine.shared.releasePrivateProfile(identifier: container.id)
            }
        }
    }

    func wrapWithEnvironment<Content: View>(
        _ content: Content,
        window: NSWindow?,
        cornerRadius: CGFloat = 0
    ) -> AnyView {
        AnyView(
            LocalizedEnvironmentWrapper {
                content
            }
            .environment(\.window, window)
            .environment(\.browserContentCornerRadius, cornerRadius)
            .environmentObject(appState)
            .environmentObject(tabManager)
            .environmentObject(historyManager)
            .environmentObject(mediaController)
            .environmentObject(keyModifierListener)
            .environmentObject(CustomKeyboardShortcutManager.shared)
            .environmentObject(AppearanceManager.shared)
            .environmentObject(DefaultBrowserManager.shared)
            .environmentObject(downloadManager)
            .environmentObject(updateService)
            .environmentObject(privacyMode)
            .environmentObject(sidebarManager)
            .environmentObject(toolbarManager)
            .environmentObject(dialogManager)
            .environmentObject(ToastManager.shared)
            .modelContext(tabContext)
            .withTheme()
            .enableInjectionIfDebug()
        )
    }
}

struct LocalizedEnvironmentWrapper<Content: View>: View {
    @ObservedObject private var localizationManager = LocalizationManager.shared
    let content: () -> Content

    var body: some View {
        content()
            .environmentObject(localizationManager)
            .environment(\.locale, localizationManager.locale)
    }
}

struct LinoRoot: View {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var services: WindowServicesHost

    init(isPrivate: Bool = false) {
        _services = StateObject(wrappedValue: WindowServicesHost(isPrivate: isPrivate))
    }

    var body: some View {
        BrowserShellRepresentable(services: services)
            .ignoresSafeArea(.all)
            .onReceive(NotificationCenter.default.publisher(for: .openSettingsWindow)) { note in
                let targetWindow = note.object as? NSWindow
                if let targetWindow, targetWindow !== services.window {
                    return
                }
                if targetWindow == nil, services.window !== NSApp.keyWindow {
                    return
                }
                openWindow(id: "settings")
            }
    }
}
