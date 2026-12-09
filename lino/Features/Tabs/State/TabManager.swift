import SwiftData
import SwiftUI

// MARK: - Tab Manager

private struct ClosedTabSnapshot {
    let id: UUID
    let containerID: UUID
    let url: URL
    let savedURL: URL?
    let title: String
    let favicon: URL?
    let faviconLocalFile: URL?
    let createdAt: Date
    let lastAccessedAt: Date?
    let type: TabType
    let order: Int
    let backgroundColorHex: String
    let isPrivate: Bool

    init(tab: Tab) {
        id = tab.id
        containerID = tab.container.id
        url = tab.url
        savedURL = tab.savedURL
        title = tab.title
        favicon = tab.favicon
        faviconLocalFile = tab.faviconLocalFile
        createdAt = tab.createdAt
        lastAccessedAt = tab.lastAccessedAt
        type = tab.type
        order = tab.order
        backgroundColorHex = tab.backgroundColorHex
        isPrivate = tab.isPrivate
    }
}

@MainActor
// swiftlint:disable:next type_body_length
class TabManager: ObservableObject {
    @Published var activeContainer: TabContainer?
    @Published var activeTab: Tab?
    let modelContainer: ModelContainer
    let modelContext: ModelContext
    let mediaController: MediaController

    var recentTabs: [Tab] {
        guard let container = activeContainer else { return [] }
        return Array(container.tabs
            .sorted { ($0.lastAccessedAt ?? Date.distantPast) > ($1.lastAccessedAt ?? Date.distantPast) }
            .prefix(SettingsStore.shared.maxRecentTabs)
        )
    }

    /// Note: Could be made injectable via init parameter if preferred
    let tabSearchingService: TabSearchingProviding
    weak var defaultHistoryManager: HistoryManager?
    weak var defaultDownloadManager: DownloadManager?

    private var cleanupTimer: Timer?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var deferredSaveWorkItem: DispatchWorkItem?
    private var cachedContainers: [TabContainer]?
    private var recentlyClosedTabs: [ClosedTabSnapshot] = []
    private let maxRecentlyClosedTabs = 5
    private nonisolated static let physicalMemoryGB: UInt64 = ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024)
    nonisolated static let defaultMaxLiveWebViews: Int = {
        if physicalMemoryGB <= 8 { return 5 }
        if physicalMemoryGB <= 16 { return 7 }
        return 8
    }()
    nonisolated static let defaultMaxLivePinnedOrFavWebViews: Int = {
        if physicalMemoryGB <= 8 { return 4 }
        if physicalMemoryGB <= 16 { return 6 }
        return 8
    }()
    nonisolated static let defaultPinnedFavIdleTimeout: TimeInterval = {
        if physicalMemoryGB <= 8 { return 15 * 60 }
        if physicalMemoryGB <= 16 { return 20 * 60 }
        return 30 * 60
    }()

    init(
        modelContainer: ModelContainer,
        modelContext: ModelContext,
        mediaController: MediaController,
        tabSearchingService: TabSearchingProviding = TabSearchingService()
    ) {
        self.modelContainer = modelContainer
        self.modelContext = modelContext
        self.mediaController = mediaController
        self.tabSearchingService = tabSearchingService

        initializeActiveContainerAndTab()

        // Start automatic cleanup timer (every minute) and memory pressure monitor
        startCleanupTimer()
        startMemoryPressureMonitoring()
    }

    // MARK: - Public API's

    func search(_ text: String) -> [Tab] {
        tabSearchingService.search(
            text,
            activeContainer: activeContainer,
            modelContext: modelContext
        )
    }

    func openFromEngine(
        engineName: SearchEngineID,
        query: String,
        historyManager: HistoryManager,
        isPrivate: Bool
    ) {
        if let url = SearchEngineService().getSearchURLForEngine(
            engineName: engineName,
            query: query
        ) {
            openTab(url: url, historyManager: historyManager, isPrivate: isPrivate)
        }
    }

    func isActive(_ tab: Tab) -> Bool {
        if let activeTab = self.activeTab {
            return activeTab.id == tab.id
        }
        return false
    }

    func togglePinTab(_ tab: Tab) {
        if tab.type == .pinned {
            tab.type = .normal
            tab.savedURL = nil
        } else {
            tab.type = .pinned
            tab.savedURL = tab.url
        }

        try? modelContext.save()
    }

    func toggleFavTab(_ tab: Tab) {
        if tab.type == .fav {
            tab.type = .normal
            tab.savedURL = nil
        } else {
            tab.type = .fav
            tab.savedURL = tab.url
        }

        try? modelContext.save()
    }

    // MARK: - Container Public API's

    func moveTabToContainer(_ tab: Tab, toContainer: TabContainer) {
        tab.container = toContainer
        try? modelContext.save()
    }

    private func initializeActiveContainerAndTab() {
        // Ensure containers are fetched
        let containers = fetchContainers()

        // Get the last accessed container
        if let lastAccessedContainer = containers.first {
            activeContainer = lastAccessedContainer
            // Get the last accessed tab from the active container
            if let lastAccessedTab = lastAccessedContainer.tabs
                .sorted(by: { ($0.lastAccessedAt ?? Date.distantPast) > ($1.lastAccessedAt ?? Date.distantPast) })
                .first
            {
                activeTab = lastAccessedTab
                activeTab?.maybeIsActive = true
            }
        } else {
            let newContainer = createContainer()
            activeContainer = newContainer
        }
    }

    @discardableResult
    func createContainer(name: String = "Default", emoji: String = "•", isEphemeral: Bool = false) -> TabContainer {
        let newContainer = TabContainer(name: name, emoji: emoji, isEphemeral: isEphemeral)
        modelContext.insert(newContainer)
        var env = SpaceEnvironmentSettings.defaultSettings(for: newContainer.id)
        env.isEphemeral = isEphemeral
        SettingsStore.shared.setEnvironmentSettings(env, for: newContainer.id)
        activeContainer = newContainer
        self.activeTab = nil
        cachedContainers = nil
        try? modelContext.save()
        return newContainer
    }

    @discardableResult
    func duplicateContainer(_ source: TabContainer) -> TabContainer {
        let copy = TabContainer(
            name: "\(source.name) Copy",
            emoji: source.emoji,
            isEphemeral: source.isEphemeral
        )
        modelContext.insert(copy)

        let sourcePrivacy = SettingsStore.shared.privacySettings(for: source.id)
        SettingsStore.shared.setPrivacySettings(sourcePrivacy, for: copy.id)

        let sourceEnv = SettingsStore.shared.environmentSettings(for: source.id)
        SettingsStore.shared.setEnvironmentSettings(sourceEnv, for: copy.id)

        activeContainer = copy
        self.activeTab = nil
        cachedContainers = nil
        try? modelContext.save()
        return copy
    }

    func openStartupTabsIfNeeded(
        for container: TabContainer,
        historyManager: HistoryManager,
        downloadManager: DownloadManager
    ) {
        let env = SettingsStore.shared.environmentSettings(for: container.id)
        let enabledURLs = env.startupURLs.filter(\.isEnabled).compactMap { URL(string: $0.urlString) }
        guard !enabledURLs.isEmpty, container.tabs.isEmpty else { return }

        for (index, url) in enabledURLs.enumerated() {
            openTab(
                url: url,
                historyManager: historyManager,
                downloadManager: downloadManager,
                focusAfterOpening: index == 0,
                isPrivate: env.isEphemeral
            )
        }
    }

    func renameContainer(_ container: TabContainer, name: String, emoji: String) {
        container.name = name
        container.emoji = emoji
        try? modelContext.save()
    }

    func deleteContainer(_ container: TabContainer) {
        let containerId = container.id
        let wasActiveContainer = activeContainer?.id == containerId
        let tabsSnapshot = Array(container.tabs)

        SingBoxManager.shared.stopInstance(for: containerId)

        // Detach from UI first so deleting a Space with large history stays responsive.
        prepareForContainerDeletion(isActiveContainer: wasActiveContainer)
        if let cached = cachedContainers {
            cachedContainers = cached.filter { $0.id != containerId }
        } else {
            cachedContainers = nil
        }
        objectWillChange.send()
        activateFallbackContainerIfNeeded(afterDeletingActiveContainer: wasActiveContainer)

        Task { @MainActor in
            try? PasswordManagerService.shared.deleteEntries(for: containerId)
            LinoPasskeyAuthenticator.shared.deletePasskeys(for: containerId)

            for (index, tab) in tabsSnapshot.enumerated() {
                if tab.isWebViewReady {
                    tab.destroyWebView()
                }
                mediaController.removeSession(for: tab.id)
                if index % 6 == 5 {
                    await Task.yield()
                }
            }

            await deleteHistoryInBatches(for: containerId)

            if let persistedContainer = fetchContainer(id: containerId) {
                for (index, tab) in Array(persistedContainer.tabs).enumerated() {
                    modelContext.delete(tab)
                    if index % 40 == 39 {
                        await Task.yield()
                    }
                }
                for folder in Array(persistedContainer.folders) {
                    modelContext.delete(folder)
                }

                // Save child deletions before deleting the container.
                // SwiftData can fail when parent and children are removed in one pass
                // while non-optional inverse relationships still exist.
                try? modelContext.save()
                await Task.yield()

                if let containerToDelete = fetchContainer(id: containerId) {
                    modelContext.delete(containerToDelete)
                    try? modelContext.save()
                }
            }

            cachedContainers = nil
            SettingsStore.shared.removeContainerSettings(for: containerId)
            objectWillChange.send()

            // Website-data wipe can be slow; keep it after the Space is gone from UI/DB.
            await PrivacyService.clearAllWebsiteData(for: containerId)
        }
    }

    func activateContainer(_ container: TabContainer, activateLastAccessedTab: Bool = true) {
        if activeContainer?.id == container.id {
            return
        }

        let now = Date()
        let previousTab = activeTab
        activeContainer = container
        container.lastAccessedAt = now

        // Set the most recently accessed tab in the container
        if activateLastAccessedTab,
           let lastAccessedTab = container.tabs.max(by: {
               ($0.lastAccessedAt ?? .distantPast) < ($1.lastAccessedAt ?? .distantPast)
           }),
           lastAccessedTab.isWebViewReady
        {
            if previousTab?.id != lastAccessedTab.id, previousTab?.isPlayingMedia == false {
                previousTab?.browserPage?.setHidden(true)
            }
            activeTab?.maybeIsActive = false
            activeTab = lastAccessedTab
            activeTab?.maybeIsActive = true
            lastAccessedTab.browserPage?.setHidden(false)
            lastAccessedTab.lastAccessedAt = now
        } else {
            if previousTab?.isPlayingMedia == false {
                previousTab?.browserPage?.setHidden(true)
            }
            activeTab?.maybeIsActive = false
            activeTab = nil
        }

        scheduleDeferredSave()
    }

    private func scheduleDeferredSave() {
        deferredSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            try? self?.modelContext.save()
        }
        deferredSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
    }

    // MARK: - Tab Public API's

    func addTab(
        title: String = "Untitled",
        // Will Always Work
        url: URL = URL(string: "about:blank")!,
        container: TabContainer,
        favicon: URL? = nil,
        historyManager: HistoryManager? = nil,
        downloadManager: DownloadManager? = nil,
        isPrivate: Bool
    ) -> Tab {
        let cleanHost: String? = {
            guard let host = url.host else { return nil }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }()
        let newTab = Tab(
            url: url,
            title: cleanHost ?? "New Tab",
            favicon: favicon,
            container: container,
            type: .normal,
            isPlayingMedia: false,
            order: container.tabs.count + 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: self,
            isPrivate: isPrivate
        )
        modelContext.insert(newTab)
        container.tabs.append(newTab)
        activeTab?.maybeIsActive  = false
        activeTab = newTab
        activeTab?.maybeIsActive  = true
        newTab.lastAccessedAt = Date()
        container.lastAccessedAt = Date()

        // Initialize the WebView for the new active tab
        newTab.restoreTransientState(
            historyManager: historyManager ?? resolvedHistoryManager(),
            downloadManager: downloadManager ?? resolvedDownloadManager(),
            tabManager: self,
            isPrivate: isPrivate
        )

        enforceLiveWebViewBudget()
        scheduleDeferredSave()
        return newTab
    }

    @discardableResult
    func openTab(
        url: URL,
        historyManager: HistoryManager,
        downloadManager: DownloadManager? = nil,
        focusAfterOpening: Bool = true,
        isPrivate: Bool,
        loadSilently: Bool = false
    ) -> Tab? {
        if let container = activeContainer {
            let effectivePrivate = isPrivate || container.isEphemeral
                || SettingsStore.shared.environmentSettings(for: container.id).isEphemeral
            let host = url.host
            let faviconURL = host.flatMap { FaviconService.shared.faviconURL(for: $0) }
            let cleanTitle: String = {
                if let host, !host.isEmpty {
                    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                }
                if url.isFileURL {
                    return url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
                }
                return url.absoluteString
            }()

            let newTab = Tab(
                url: url,
                title: cleanTitle,
                favicon: faviconURL,
                container: container,
                type: .normal,
                isPlayingMedia: false,
                order: container.tabs.count + 1,
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: self,
                isPrivate: effectivePrivate
            )
            modelContext.insert(newTab)
            container.tabs.append(newTab)

            if focusAfterOpening {
                activateTab(newTab)
            }
            if focusAfterOpening || loadSilently {
                // Initialize the WebView for the new active tab
                newTab.restoreTransientState(
                    historyManager: historyManager,
                    downloadManager: downloadManager ?? resolvedDownloadManager(),
                    tabManager: self,
                    isPrivate: effectivePrivate
                )
            }

            container.lastAccessedAt = Date()
            if focusAfterOpening || loadSilently {
                enforceLiveWebViewBudget()
            }
            scheduleDeferredSave()
            return newTab
        }
        return nil
    }

    @discardableResult
    func openTabInContainer(
        _ container: TabContainer,
        url: URL,
        historyManager: HistoryManager? = nil,
        downloadManager: DownloadManager? = nil,
        focusAfterOpening: Bool = false,
        isPrivate: Bool? = nil,
        loadSilently: Bool = true,
        isAgentControlled: Bool = false,
        initialLiteMode: Bool = false,
        deferInitialLoad: Bool = false
    ) -> Tab {
        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let effectivePrivate = isPrivate ?? (container.isEphemeral || envSettings.isEphemeral)
        let host = url.host ?? url.absoluteString
        let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let faviconURL = url.host.flatMap { FaviconService.shared.faviconURL(for: $0) }
        let resolvedHistory = historyManager ?? resolvedHistoryManager()
        let resolvedDownload = downloadManager ?? resolvedDownloadManager()

        let newTab = Tab(
            url: url,
            title: cleanHost,
            favicon: faviconURL,
            container: container,
            type: .normal,
            isPlayingMedia: false,
            order: container.tabs.count + 1,
            historyManager: resolvedHistory,
            downloadManager: resolvedDownload,
            tabManager: self,
            isPrivate: effectivePrivate
        )
        newTab.isAgentControlled = isAgentControlled
        newTab.isAgentLiteMode = initialLiteMode
        modelContext.insert(newTab)
        container.tabs.append(newTab)

        if focusAfterOpening {
            activateTab(newTab)
        }
        if focusAfterOpening || loadSilently {
            newTab.restoreTransientState(
                historyManager: resolvedHistory,
                downloadManager: resolvedDownload,
                tabManager: self,
                isPrivate: effectivePrivate,
                initialLiteMode: initialLiteMode && !focusAfterOpening,
                deferInitialLoad: deferInitialLoad
            )
            if !focusAfterOpening {
                newTab.browserPage?.ensureOffscreenViewportIfNeeded()
            }
        }

        container.lastAccessedAt = Date()
        if focusAfterOpening || loadSilently {
            enforceLiveWebViewBudget()
        }
        scheduleDeferredSave()
        return newTab
    }

    @discardableResult
    func openPopupTab(
        in container: TabContainer,
        url: URL?,
        page: BrowserPage,
        historyManager: HistoryManager? = nil,
        downloadManager: DownloadManager? = nil,
        focusAfterOpening: Bool = true,
        isPrivate: Bool
    ) -> Tab {
        let resolvedURL = url ?? URL(string: "about:blank")!
        let cleanHost: String? = {
            guard let host = resolvedURL.host, !host.isEmpty else { return nil }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }()
        let faviconURL = resolvedURL.host.flatMap { FaviconService.shared.faviconURL(for: $0) }
        let resolvedHistory = historyManager ?? resolvedHistoryManager()
        let resolvedDownload = downloadManager ?? resolvedDownloadManager()

        let newTab = Tab(
            url: resolvedURL,
            title: cleanHost ?? "New Tab",
            favicon: faviconURL,
            container: container,
            type: .normal,
            isPlayingMedia: false,
            order: container.tabs.count + 1,
            historyManager: resolvedHistory,
            downloadManager: resolvedDownload,
            tabManager: self,
            isPrivate: isPrivate
        )
        newTab.isPopupTab = true
        modelContext.insert(newTab)
        container.tabs.append(newTab)

        newTab.attachExistingBrowserPage(
            page,
            historyManager: resolvedHistory,
            downloadManager: resolvedDownload,
            tabManager: self,
            isPrivate: isPrivate
        )

        if focusAfterOpening {
            activateTab(newTab)
        } else {
            enforceLiveWebViewBudget()
            scheduleDeferredSave()
        }

        container.lastAccessedAt = Date()
        return newTab
    }

    func reorderTabs(from: Tab, toTab: Tab) {
        from.container.reorderTabs(from: from, to: toTab)
        try? modelContext.save()
    }

    func switchSections(from: Tab, toTab: Tab) {
        from.switchSections(from: from, to: toTab)
        try? modelContext.save()
    }

    func closeTab(tab: Tab, shouldTrackForRestore: Bool = true) {
        // If the closed tab was active, select another tab
        if self.activeTab?.id == tab.id {
            if let nextTab = tab.container.tabs
                .filter({ $0.id != tab.id && $0.isWebViewReady })
                .sorted(by: { $0.lastAccessedAt ?? Date.distantPast > $1.lastAccessedAt ?? Date.distantPast })
                .first
            {
                self.activateTab(nextTab)

                //            } else if let nextContainer = containers.first(where: { $0.id != tab.container.id }) {
                //                self.activateContainer(nextContainer)
                //
            } else {
                self.activeTab = nil
            }
        } else {
            self.activeTab = activeTab
        }
        if let nextActive = activeTab, !nextActive.isWebViewReady,
           let historyManager = tab.historyManager ?? defaultHistoryManager,
           let downloadManager = tab.downloadManager ?? defaultDownloadManager
        {
            nextActive.restoreTransientState(
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: self,
                isPrivate: nextActive.isPrivate
            )
        }
        if shouldTrackForRestore, tab.type == .normal, !tab.isPopupTab {
            trackRecentlyClosedTab(tab)
        }
        let tabID = tab.id
        let isNormalTab = tab.type == .normal
        if isNormalTab {
            modelContext.delete(tab)
            try? modelContext.save()
        } else {
            tab.isWebViewReady = false
        }
        mediaController.removeSession(for: tabID)
        tab.stopMedia { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                tab.destroyWebView()
                if !isNormalTab {
                    try? self.modelContext.save()
                }
            }
        }
        self.activeTab?.maybeIsActive = true
    }

    func closeActiveTab() {
        if let tab = activeTab {
            closeTab(tab: tab)
        } else {
            NSApp.keyWindow?.close()
        }
    }

    func restoreLastTab() {
        guard let snapshot = recentlyClosedTabs.popLast() else { return }
        let container = fetchContainers()
            .first(where: { $0.id == snapshot.containerID }) ?? activeContainer ?? createContainer()

        shiftRestoredTabOrders(in: container, restoring: snapshot)

        let restoredTab = Tab(
            id: snapshot.id,
            url: snapshot.url,
            title: snapshot.title,
            favicon: snapshot.favicon,
            container: container,
            type: snapshot.type,
            order: snapshot.order,
            tabManager: self,
            isPrivate: snapshot.isPrivate
        )
        restoredTab.savedURL = snapshot.savedURL
        restoredTab.faviconLocalFile = snapshot.faviconLocalFile
        restoredTab.createdAt = snapshot.createdAt
        restoredTab.lastAccessedAt = snapshot.lastAccessedAt
        restoredTab.backgroundColorHex = snapshot.backgroundColorHex

        modelContext.insert(restoredTab)
        container.tabs.append(restoredTab)
        activateTab(restoredTab)
        try? modelContext.save()
    }

    func activateTab(_ tab: Tab) {
        if activeTab?.id == tab.id {
            return
        }

        let previousTab = activeTab
        if let previousTab, !previousTab.isPlayingMedia {
            previousTab.browserPage?.setHidden(true)
        }

        let now = Date()
        // Activate the tab
        activeTab?.maybeIsActive = false
        activeTab = tab
        activeTab?.maybeIsActive = true
        tab.lastAccessedAt = now
        if activeContainer?.id != tab.container.id {
            activeContainer = tab.container
            tab.container.lastAccessedAt = now
        }

        // Lazy load WebView if not ready
        if !tab.isWebViewReady {
            tab.isAgentLiteMode = false
            tab.restoreTransientState(
                historyManager: tab.historyManager ?? resolvedHistoryManager(),
                downloadManager: tab.downloadManager ?? resolvedDownloadManager(),
                tabManager: self,
                isPrivate: tab.isPrivate
            )
        } else if tab.isAgentLiteMode {
            // Auto-upgrade smart lite Agent tab to full rendering when the user views it
            tab.isAgentLiteMode = false
            if let page = tab.browserPage {
                Task { @MainActor in
                    await page.setLiteResourceBlocking(false)
                    page.reload()
                }
            }
        }
        tab.browserPage?.setHidden(false)
        if !tab.colorUpdated {
            tab.updateHeaderColor()
        }
        enforceLiveWebViewBudget()
        scheduleDeferredSave()
    }

    func teardownAllLiveWebViews() {
        for container in fetchContainers() {
            for tab in container.tabs where tab.browserPage != nil {
                mediaController.removeSession(for: tab.id)
                tab.destroyWebView()
            }
        }
    }

    private func resolvedHistoryManager() -> HistoryManager {
        if let defaultHistoryManager { return defaultHistoryManager }
        return HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
    }

    private func resolvedDownloadManager() -> DownloadManager {
        if let defaultDownloadManager { return defaultDownloadManager }
        return DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
    }

    /// Evicts least-recently-accessed background WebViews using a tiered budget:
    /// - `.normal` tabs are capped at `maxLiveCount` (default 8).
    /// - `.pinned` / `.fav` tabs have an independent higher tier (`maxLivePinnedOrFavCount`, default 8)
    ///   and are only hibernated once idle beyond `pinnedFavIdleTimeout` (or under memory pressure).
    /// Active, media-playing, and agent-protected tabs are always exempt.
    func enforceLiveWebViewBudget(
        maxLiveCount: Int = TabManager.defaultMaxLiveWebViews,
        maxLivePinnedOrFavCount: Int = TabManager.defaultMaxLivePinnedOrFavWebViews,
        pinnedFavIdleTimeout: TimeInterval = TabManager.defaultPinnedFavIdleTimeout,
        containers: [TabContainer]? = nil
    ) {
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let now = Date()
        var liveNormalTabs: [Tab] = []
        var livePinnedFavTabs: [Tab] = []
        var liveProtectedAgentTabs: [Tab] = []
        var activeCount = 0

        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if tab.id == activeTab?.id {
                    activeCount += 1
                    continue
                }
                guard !tab.isPlayingMedia else {
                    continue
                }
                if AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now) {
                    liveProtectedAgentTabs.append(tab)
                    continue
                }
                if tab.type == .normal {
                    liveNormalTabs.append(tab)
                } else {
                    livePinnedFavTabs.append(tab)
                }
            }
        }

        // Cap concurrent live background Agent WebViews at maxLiveAgentWebViews (LRU eviction)
        if liveProtectedAgentTabs.count > AgentActivityTracker.maxLiveAgentWebViews {
            let excess = liveProtectedAgentTabs.count - AgentActivityTracker.maxLiveAgentWebViews
            let oldestAgentFirst = liveProtectedAgentTabs.sorted {
                AgentActivityTracker.shared.lastTouchedDate(for: $0.id) < AgentActivityTracker.shared.lastTouchedDate(for: $1.id)
            }
            for tab in oldestAgentFirst.prefix(excess) {
                tab.destroyWebView()
            }
        }

        let allowedNormalBackground = max(0, maxLiveCount - activeCount)
        if liveNormalTabs.count > allowedNormalBackground {
            let excess = liveNormalTabs.count - allowedNormalBackground
            let oldestFirst = liveNormalTabs.sorted {
                ($0.lastAccessedAt ?? .distantPast) < ($1.lastAccessedAt ?? .distantPast)
            }
            for tab in oldestFirst.prefix(excess) {
                tab.destroyWebView()
            }
        }

        if livePinnedFavTabs.count > maxLivePinnedOrFavCount {
            let idleCandidates = livePinnedFavTabs
                .filter { tab in
                    guard pinnedFavIdleTimeout > 0 else { return true }
                    let idle = now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast)
                    return idle >= pinnedFavIdleTimeout
                }
                .sorted {
                    ($0.lastAccessedAt ?? .distantPast) < ($1.lastAccessedAt ?? .distantPast)
                }
            let excess = livePinnedFavTabs.count - maxLivePinnedOrFavCount
            for tab in idleCandidates.prefix(excess) {
                tab.destroyWebView()
            }
        }
    }

    /// Clean up old tabs that haven't been accessed recently to preserve memory
    func cleanupOldTabs(containers: [TabContainer]? = nil) {
        let timeout = SettingsStore.shared.tabAliveTimeout
        // Skip cleanup if set to "Never" (365 days)
        guard timeout < 365 * 24 * 60 * 60 else { return }

        let allContainers = containers ?? fetchContainers()
        for container in allContainers {
            for tab in container.tabs {
                if !tab.isAlive,
                   tab.isWebViewReady,
                   tab.id != activeTab?.id,
                   !tab.isPlayingMedia,
                   tab.type == .normal,
                   !AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id)
                {
                    tab.destroyWebView()
                }
            }
        }
    }

    /// Completely remove old normal tabs that haven't been accessed for a long time
    func removeOldTabs(containers: [TabContainer]? = nil) {
        let cutoffDate = Date().addingTimeInterval(-SettingsStore.shared.tabRemovalTimeout)
        let allContainers = containers ?? fetchContainers()

        for container in allContainers {
            let tabsToClose = container.tabs.filter { tab in
                guard let lastAccessed = tab.lastAccessedAt else { return false }
                return lastAccessed < cutoffDate
                    && tab.id != activeTab?.id
                    && !tab.isPlayingMedia
                    && tab.type == .normal
            }
            for tab in tabsToClose {
                closeTab(tab: tab, shouldTrackForRestore: false)
            }
        }
    }

    /// Remove tabs in containers that have a per-space autoClearTabsAfter setting
    func autoClearContainerTabs(containers: [TabContainer]? = nil) {
        let settings = SettingsStore.shared
        let allContainers = containers ?? fetchContainers()

        for container in allContainers {
            let policy = settings.autoClearTabsAfter(for: container.id)
            guard let timeout = policy.seconds else { continue }

            let cutoffDate = Date().addingTimeInterval(-timeout)
            let tabsToClose = container.tabs.filter { tab in
                guard let lastAccessed = tab.lastAccessedAt else { return false }
                return lastAccessed < cutoffDate
                    && tab.id != activeTab?.id
                    && !tab.isPlayingMedia
                    && tab.type == .normal
            }
            for tab in tabsToClose {
                closeTab(tab: tab)
            }
        }
    }

    private func runPeriodicCleanup() {
        let allContainers = fetchContainers()
        cleanupOldTabs(containers: allContainers)
        removeOldTabs(containers: allContainers)
        autoClearContainerTabs(containers: allContainers)
        enforceLiveWebViewBudget(containers: allContainers)
    }

    /// Start the automatic cleanup timer
    private func startCleanupTimer() {
        let timer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.runPeriodicCleanup()
            }
        }
        timer.tolerance = 10.0
        cleanupTimer = timer
    }

    private func startMemoryPressureMonitoring() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = source.data
            let allContainers = self.fetchContainers()
            if event.contains(.critical) {
                self.enforceLiveWebViewBudget(
                    maxLiveCount: 1,
                    maxLivePinnedOrFavCount: 2,
                    pinnedFavIdleTimeout: 0,
                    containers: allContainers
                )
            } else if event.contains(.warning) {
                self.enforceLiveWebViewBudget(
                    maxLiveCount: 4,
                    maxLivePinnedOrFavCount: 6,
                    pinnedFavIdleTimeout: 15 * 60,
                    containers: allContainers
                )
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    deinit {
        cleanupTimer?.invalidate()
        memoryPressureSource?.cancel()
    }

    /// Activate a tab by its persistent id. If the tab is in a
    /// different container, also activate that container.
    func activateTab(id: UUID) {
        let allContainers = fetchContainers()
        for container in allContainers {
            if let tab = container.tabs.first(where: { $0.id == id }) {
                activateContainer(container)
                activateTab(tab)
                return
            }
        }
    }

    func selectTabAtIndex(_ index: Int) {
        guard let container = activeContainer else { return }

        // Match the sidebar ordering: favorites, then pinned, then normal tabs
        // All sorted by order in descending order
        let favoriteTabs = container.tabs
            .filter { $0.type == .fav }
            .sorted(by: { $0.order > $1.order })

        let pinnedTabs = container.tabs
            .filter { $0.type == .pinned }
            .sorted(by: { $0.order > $1.order })

        let normalTabs = container.tabs
            .filter { $0.type == .normal }
            .sorted(by: { $0.order > $1.order })

        // Combine all tabs in the same order as the sidebar
        let allTabs = favoriteTabs + pinnedTabs + normalTabs

        // Handle special case: Command+9 selects the last tab
        let targetIndex = (index == 9) ? allTabs.count - 1 : index - 1

        // Validate index is within bounds
        guard targetIndex >= 0, targetIndex < allTabs.count else { return }

        let targetTab = allTabs[targetIndex]
        activateTab(targetTab)
    }

    func fetchContainers() -> [TabContainer] {
        do {
            let descriptor = FetchDescriptor<TabContainer>(sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)])
            let fetched = try modelContext.fetch(descriptor)
            cachedContainers = fetched
            return fetched
        } catch {
            // Failed to fetch containers
        }
        return []
    }

    func reloadImportedContainers(selecting preferredContainerId: UUID? = nil) {
        cachedContainers = nil
        let containers = fetchContainers()
        if let preferredContainerId,
           let target = containers.first(where: { $0.id == preferredContainerId })
        {
            activateContainer(target)
        } else if let current = activeContainer,
                  let refreshed = containers.first(where: { $0.id == current.id })
        {
            activeContainer = refreshed
        }
        objectWillChange.send()
    }

    func updateInspectableDebuggingOnLiveTabs(_ enabled: Bool) {
        for container in cachedContainers ?? fetchContainers() {
            for tab in container.tabs where tab.isWebViewReady {
                tab.refreshBrowserPageForPrivacySettings()
            }
        }
    }

    func duplicateTab(_ tab: Tab) {
        // Create a new tab using the existing openTab method
        guard let historyManager = tab.historyManager else { return }
        guard let newTab = openTab(
            url: tab.url,
            historyManager: historyManager,
            downloadManager: tab.downloadManager,
            focusAfterOpening: false,
            isPrivate: tab.isPrivate,
            loadSilently: true
        ) else { return }
        self.reorderTabs(from: tab, toTab: newTab)
    }

    func refreshPrivacySettings(for containerId: UUID, reloadTabs: Bool = false) {
        guard let container = fetchContainer(id: containerId) else { return }

        let loadedTabs = container.tabs.filter(\.isWebViewReady)
        guard !loadedTabs.isEmpty else { return }

        for tab in loadedTabs {
            tab.refreshBrowserPageForPrivacySettings(reloadAfterApplying: reloadTabs)
        }
    }

    func refreshAllPrivacySettings(reloadTabs: Bool = false) {
        guard let allContainers = try? modelContext.fetch(FetchDescriptor<TabContainer>()) else { return }
        for container in allContainers {
            let loadedTabs = container.tabs.filter(\.isWebViewReady)
            for tab in loadedTabs {
                tab.refreshBrowserPageForPrivacySettings(reloadAfterApplying: reloadTabs)
            }
        }
    }

    private func trackRecentlyClosedTab(_ tab: Tab) {
        recentlyClosedTabs.append(ClosedTabSnapshot(tab: tab))
        if recentlyClosedTabs.count > maxRecentlyClosedTabs {
            recentlyClosedTabs.removeFirst(recentlyClosedTabs.count - maxRecentlyClosedTabs)
        }
    }

    private func shiftRestoredTabOrders(in container: TabContainer, restoring snapshot: ClosedTabSnapshot) {
        for tab in container.tabs where tab.type == snapshot.type && tab.order >= snapshot.order {
            tab.order += 1
        }
    }
}

private extension TabManager {
    func fetchContainer(id: UUID) -> TabContainer? {
        let descriptor = FetchDescriptor<TabContainer>(
            predicate: #Predicate { $0.id == id }
        )

        do {
            return try modelContext.fetch(descriptor).first
        } catch {
            return nil
        }
    }

    func prepareForContainerDeletion(isActiveContainer: Bool) {
        guard isActiveContainer else { return }

        activeTab?.maybeIsActive = false
        activeTab = nil
        activeContainer = nil
    }

    func deleteContainerContents(_ container: TabContainer, containerId: UUID) {
        for tab in Array(container.tabs) {
            if tab.isWebViewReady {
                tab.destroyWebView()
            }
            mediaController.removeSession(for: tab.id)
            modelContext.delete(tab)
        }

        for folder in Array(container.folders) {
            modelContext.delete(folder)
        }

        for history in fetchHistory(for: containerId) {
            modelContext.delete(history)
        }
    }

    /// Deletes history in chunks so huge Spaces (thousands of visits) don't freeze the UI.
    private func deleteHistoryInBatches(for containerId: UUID, batchSize: Int = 400) async {
        while !Task.isCancelled {
            var descriptor = FetchDescriptor<History>(
                predicate: #Predicate { $0.container?.id == containerId }
            )
            descriptor.fetchLimit = batchSize

            let batch: [History]
            do {
                batch = try modelContext.fetch(descriptor)
            } catch {
                return
            }
            guard !batch.isEmpty else { return }

            for history in batch {
                modelContext.delete(history)
            }
            try? modelContext.save()
            await Task.yield()
        }
    }

    func activateFallbackContainerIfNeeded(afterDeletingActiveContainer wasActiveContainer: Bool) {
        guard wasActiveContainer else { return }

        if let nextContainer = fetchContainers().first {
            activateContainer(nextContainer)
        } else {
            _ = createContainer()
        }
    }

    func fetchHistory(for containerId: UUID) -> [History] {
        let descriptor = FetchDescriptor<History>(
            predicate: #Predicate { $0.container?.id == containerId }
        )

        do {
            return try modelContext.fetch(descriptor)
        } catch {
            return []
        }
    }
}
