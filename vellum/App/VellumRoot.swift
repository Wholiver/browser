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

/// Holds window-scoped services with zero `@Published` properties so `VellumRoot.body`
/// does not re-evaluate when individual services publish high-frequency updates.
@MainActor
private final class WindowServicesHost: ObservableObject {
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

    init(isPrivate: Bool) {
        self.privacyMode = PrivacyMode(isPrivate: isPrivate)

        let container: ModelContainer
        let modelContext: ModelContext
        do {
            container = try ModelConfiguration.createVellumContainer(isPrivate: isPrivate)
            modelContext = ModelContext(container)
        } catch {
            deleteSwiftDataStore("VellumData.sqlite")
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
                title: "Quit Vellum?",
                message: "Are you sure you want to quit?",
                iconImage: Image("VellumColorLogo"),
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
                self.tabManager.refreshPrivacySettings(for: containerId)
            }
        }
        observe(.spaceEnvironmentSettingsChanged) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, let containerId = note.userInfo?["containerId"] as? UUID else { return }
                self.tabManager.refreshPrivacySettings(for: containerId)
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
                if let page = self.tabManager.activeTab?.browserPage {
                    page.setPageZoom(min(4.0, page.pageZoom + 0.15))
                }
            }
        }
        observe(.zoomOut) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                if let page = self.tabManager.activeTab?.browserPage {
                    page.setPageZoom(max(0.25, page.pageZoom - 0.15))
                }
            }
        }
        observe(.zoomReset) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
                self.tabManager.activeTab?.browserPage?.setPageZoom(1.0)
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
}

private struct WindowFullscreenBridge: View {
    @ObservedObject var appState: AppState

    var body: some View {
        WindowAccessor(
            isFullscreen: Binding(
                get: { appState.isFullscreen },
                set: { newValue in appState.isFullscreen = newValue }
            )
        )
    }
}

struct VellumRoot: View {
    @StateObject private var services: WindowServicesHost
    @ObservedObject private var localizationManager = LocalizationManager.shared
    private let toastManager = ToastManager.shared

    #if DEBUG && canImport(Inject)
    @ObserveInjection var inject
    #endif

    @State private var window: NSWindow?

    init(isPrivate: Bool = false) {
        _services = StateObject(wrappedValue: WindowServicesHost(isPrivate: isPrivate))
    }

    var body: some View {
        BrowserView()
            .background(WindowReader(window: $window))
            .background(WindowFullscreenBridge(appState: services.appState))
            .environment(\.window, window)
            .environmentObject(services.appState)
            .environmentObject(services.tabManager)
            .environmentObject(services.historyManager)
            .environmentObject(services.mediaController)
            .environmentObject(services.keyModifierListener)
            .environmentObject(CustomKeyboardShortcutManager.shared)
            .environmentObject(AppearanceManager.shared)
            .environmentObject(services.downloadManager)
            .environmentObject(services.updateService)
            .environmentObject(services.privacyMode)
            .environmentObject(services.sidebarManager)
            .environmentObject(services.toolbarManager)
            .environmentObject(services.dialogManager)
            .environmentObject(toastManager)
            .environmentObject(localizationManager)
            .environment(\.locale, localizationManager.locale)
            .dialogs(manager: services.dialogManager)
            .modelContext(services.tabContext)
            .withTheme()
            .enableInjectionIfDebug()
            .onAppear {
                services.downloadManager.toastManager = toastManager
                if !services.privacyMode.isPrivate {
                    AgentBrowserHostRegistry.shared.register(
                        tabManager: services.tabManager,
                        historyManager: services.historyManager,
                        downloadManager: services.downloadManager
                    )
                }
                Task { @MainActor in
                    if services.tabManager.activeTab == nil {
                        BrowserEngine.shared.prewarmIfNeeded(spaceID: services.tabManager.activeContainer?.id)
                    }
                }

                services.window = window
                services.registerHandlers()
                if let window, let delegate = NSApp.delegate as? AppDelegate {
                    delegate.registerBrowserWindow(window)
                }

                if SettingsStore.shared.autoUpdateEnabled {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak updateService = services.updateService] in
                        updateService?.checkForUpdatesInBackground()
                    }
                }
            }
            .onChange(of: window) { _, newWindow in
                services.window = newWindow
                if let newWindow, let delegate = NSApp.delegate as? AppDelegate {
                    delegate.registerBrowserWindow(newWindow)
                }
            }
            .onDisappear {
                services.unregisterHandlers()
            }
    }
}
