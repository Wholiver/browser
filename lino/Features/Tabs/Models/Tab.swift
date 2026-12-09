import AppKit
import Combine
import SwiftData
import SwiftUI

enum TabType: String, Codable {
    case pinned
    case fav
    case normal
}

struct URLUpdate: Codable {
    let href: String
    let title: String
    let favicon: String?
}

final class TabNavigationState: ObservableObject {
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false

    func update(isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        if self.isLoading != isLoading { self.isLoading = isLoading }
        if self.canGoBack != canGoBack { self.canGoBack = canGoBack }
        if self.canGoForward != canGoForward { self.canGoForward = canGoForward }
    }
}

final class TabHoverState: ObservableObject {
    @Published var hoveredLinkURL: String?
}

// MARK: - Tab

@Model
class Tab: ObservableObject, Identifiable {
    var id: UUID
    var url: URL
    var urlString: String
    var savedURL: URL?
    var title: String
    var favicon: URL? // Add favicon property
    var createdAt: Date
    var lastAccessedAt: Date?

    var type: TabType
    var order: Int
    var faviconLocalFile: URL?
    var backgroundColorHex: String = ""

    //    @Transient @Published var backgroundColor: Color = Color(.black)
    @Transient var isPlayingMedia: Bool = false
    @Transient var isPopupTab: Bool = false
    @Transient var isLoading: Bool = false
    @Transient @Published var backgroundColor: Color = Color(nsColor: .windowBackgroundColor)
    @Transient var historyManager: HistoryManager?
    @Transient var downloadManager: DownloadManager?
    @Transient var tabManager: TabManager?
    @Transient var browserPage: BrowserPage?
    @Transient var pageDelegate: TabBrowserPageDelegate?
    @Transient var isWebViewReady: Bool {
        get { _isWebViewReady }
        set {
            if _isWebViewReady != newValue {
                _isWebViewReady = newValue
            }
        }
    }
    @Transient @Published private var _isWebViewReady: Bool = false
    var webViewReadyPublisher: AnyPublisher<Bool, Never> {
        $_isWebViewReady.removeDuplicates().eraseToAnyPublisher()
    }
    @Transient var loadingProgress: Double = 10.0
    @Transient @Published var colorUpdated = false
    @Transient var maybeIsActive = false
    @Transient @Published var hasNavigationError: Bool = false
    @Transient @Published var navigationError: Error?
    @Transient @Published var failedURL: URL?
    @Transient let hoverState = TabHoverState()
    @Transient var hoveredLinkURL: String? {
        get { hoverState.hoveredLinkURL }
        set {
            if hoverState.hoveredLinkURL != newValue {
                hoverState.hoveredLinkURL = newValue
            }
        }
    }
    @Transient var isPrivate: Bool = false
    @Transient var isAgentControlled: Bool = false
    @Transient var isAgentLiteMode: Bool = false
    @Transient private var headerColorWorkItem: DispatchWorkItem?
    @Transient private var lastFaviconDomain: String?
    @Transient var navigationState = TabNavigationState()
    @Transient var passwordCoordinator: PasswordAutofillCoordinator?
    @Transient @Published var passwordOverlayState: PasswordAutofillOverlayState?
    @Transient @Published var passwordTriggerOverlayState: PasswordAutofillOverlayState?
    @Transient @Published var pendingPasswordSave: PendingPasswordSaveState?
    @Transient @Published var isPasswordSavePopoverPresented: Bool = false
    @Transient @Published var pageZoom: CGFloat = 1.0
    @Transient private var lastAppliedZoomHost: String?

    @Relationship(inverse: \TabContainer.tabs) var container: TabContainer

    /// Whether this tab is considered alive (recently accessed)
    var isAlive: Bool {
        guard let lastAccessed = lastAccessedAt else { return false }
        let timeout = SettingsStore.shared.tabAliveTimeout
        return Date().timeIntervalSince(lastAccessed) < timeout
    }

    init(
        id: UUID = UUID(),
        url: URL,
        title: String,
        favicon: URL? = nil,
        container: TabContainer,
        type: TabType = .normal,
        isPlayingMedia: Bool = false,
        order: Int,
        historyManager: HistoryManager? = nil,
        downloadManager: DownloadManager? = nil,
        tabManager: TabManager? = nil,
        isPrivate: Bool
    ) {
        let nowDate = Date()
        self.id = id
        self.url = url
        self.urlString = url.absoluteString

        self.title = title
        self.favicon = favicon
        self.createdAt = nowDate
        self.lastAccessedAt = nowDate
        self.type = type
        self.isPlayingMedia = isPlayingMedia
        self.container = container
        self.order = order
        self.historyManager = historyManager
        self.downloadManager = downloadManager
        self.tabManager = tabManager
        self.isPrivate = isPrivate
        self.passwordCoordinator = PasswordAutofillCoordinator(tab: self)
        self.isWebViewReady = false
    }

    var hasCustomBackgroundColor: Bool {
        colorUpdated || !backgroundColorHex.isEmpty
    }

    func syncBackgroundColorFromHex() {
        if backgroundColorHex.isEmpty {
            backgroundColor = Color(nsColor: .windowBackgroundColor)
        } else {
            backgroundColor = Color(hex: backgroundColorHex)
        }
    }

    /// Call this whenever the color is set
    func updateBackgroundColor(_ color: Color) {
        backgroundColor = color
        backgroundColorHex = color.toHex() ?? ""
    }

    func updateURL(_ newURL: URL) {
        if url != newURL {
            url = newURL
        }
        let nextString = newURL.absoluteString
        if urlString != nextString {
            urlString = nextString
        }
    }

    func setFavicon(preferredURL: URL? = nil) {
        guard let host = self.url.host else { return }

        let lowercased = host.lowercased()
        let domain = lowercased.hasPrefix("www.") ? String(lowercased.dropFirst(4)) : lowercased
        let isSamePreferred = preferredURL == nil || preferredURL == self.favicon
        if lastFaviconDomain == domain, faviconLocalFile != nil, isSamePreferred {
            return
        }
        lastFaviconDomain = domain

        let effectivePrivate = isPrivate || container.isEphemeral
            || SettingsStore.shared.environmentSettings(for: container.id).isEphemeral

        guard let faviconURL = preferredURL ?? FaviconService.shared.faviconURL(for: domain) else { return }
        if self.favicon != faviconURL {
            self.favicon = faviconURL
        }

        // Never persist favicons from Private or Ephemeral spaces to the shared disk cache
        if effectivePrivate {
            if self.faviconLocalFile != nil {
                self.faviconLocalFile = nil
            }
            return
        }

        let safeDomain = Self.sanitizeFaviconDomain(domain)
        let saveURL = FileManager.default.faviconDirectory.appendingPathComponent("\(safeDomain).png")
        if preferredURL == nil, FileManager.default.fileExists(atPath: saveURL.path) {
            if self.faviconLocalFile != saveURL {
                self.faviconLocalFile = saveURL
            }
            return
        }

        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let proxyPort: Int? = envSettings.isIsolationEnabled && envSettings.proxyBinding.requiresSingBox
            ? SingBoxManager.shared.runningPortIfMatching(for: container.id, binding: envSettings.proxyBinding)
            : nil

        FaviconService.shared
            .downloadAndSaveFavicon(
                for: domain,
                faviconURL: faviconURL,
                to: saveURL,
                isPrivate: false,
                socks5Port: proxyPort
            ) { [weak self] sourceURL, success in
                guard let self else { return }
                if success {
                    Task { @MainActor in
                        guard self.lastFaviconDomain == domain else { return }
                        if self.faviconLocalFile != saveURL {
                            self.faviconLocalFile = saveURL
                        }
                        if let sourceURL, self.favicon != sourceURL {
                            self.favicon = sourceURL
                        }
                    }
                }
            }
    }

    private static func sanitizeFaviconDomain(_ domain: String) -> String {
        var result = String()
        result.reserveCapacity(domain.count)
        for scalar in domain.unicodeScalars {
            let v = scalar.value
            let isAllowed = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2E || v == 0x5F || v == 0x2D
            result.append(isAllowed ? Character(scalar) : "_")
        }
        return result
    }

    func switchSections(from: Tab, to: Tab) {
        from.type = to.type
        switch to.type {
        case .pinned, .fav:
            from.savedURL = from.url
        case .normal:
            from.savedURL = nil
        }
    }

    func updateHeaderColor(delay: TimeInterval = 0.25) {
        if isAgentControlled, !maybeIsActive {
            return
        }
        headerColorWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, let page = self.browserPage else { return }
            self.pageDelegate?.takeSnapshotAfterLoad(page)
        }
        headerColorWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    func updateHistory() {
        let effectivePrivate = isPrivate || container.isEphemeral
            || SettingsStore.shared.environmentSettings(for: container.id).isEphemeral
        guard !effectivePrivate else { return }
        if let historyManager = self.historyManager {
            Task { @MainActor in
                historyManager.record(
                    title: self.title,
                    url: self.url,
                    faviconURL: self.favicon,
                    faviconLocalFile: self.faviconLocalFile,
                    container: self.container
                )
            }
        }
    }

    func maintainSnapShots() {
        if !self.colorUpdated, self.maybeIsActive, self.browserPage?.isLoading == false {
            self.updateHeaderColor(delay: 0.25)
        }
    }

    func setupBrowserPageDelegate(for page: BrowserPage) {
        let delegate = TabBrowserPageDelegate()
        delegate.tab = self
        delegate.mediaController = tabManager?.mediaController
        delegate.passwordCoordinator = passwordCoordinator
        page.delegate = delegate
        pageDelegate = delegate
    }

    func goForward() {
        lastAccessedAt = Date()
        browserPage?.goForward()
        updateHeaderColor()
    }

    func goBack() {
        lastAccessedAt = Date()
        browserPage?.goBack()
        updateHeaderColor()
    }

    func restoreTransientState(
        historyManager: HistoryManager,
        downloadManager: DownloadManager,
        tabManager: TabManager,
        isPrivate: Bool,
        initialLiteMode: Bool = false,
        deferInitialLoad: Bool = false
    ) {
        // Avoid double initialization
        if browserPage != nil { return }

        if passwordCoordinator == nil {
            passwordCoordinator = PasswordAutofillCoordinator(tab: self)
        }

        let engine = BrowserEngine.shared
        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let effectivePrivate = isPrivate || container.isEphemeral || envSettings.isEphemeral
        self.isPrivate = effectivePrivate
        let profile = engine.makeProfile(
            identifier: container.id,
            isPrivate: effectivePrivate
        )
        let privacySettings = SettingsStore.shared.privacySettings(for: container.id)
        let privacyScripts = envSettings.isIsolationEnabled
            ? []
            : BrowserPrivacyService.privacyScripts(for: privacySettings)
        let userScripts = LinoBrowserScripts.userScripts()
            + privacyScripts
            + BrowserEnvironmentScriptBuilder.userScripts(for: envSettings)
        let targetURL: URL? = deferInitialLoad
            ? nil
            : ((self.type != .normal ? self.savedURL : nil) ?? self.url)
        let page = engine.makePage(
            profile: profile,
            configuration: BrowserPageConfiguration.linoDefault(
                userScripts: userScripts,
                privacySettings: privacySettings,
                environmentSettings: envSettings
            ),
            delegate: nil,
            initialURL: targetURL,
            initialLiteMode: initialLiteMode
        )
        isAgentLiteMode = initialLiteMode
        if isAgentControlled {
            page.ensureAgentRuntimeInstalled()
        }
        browserPage = page

        self.historyManager = historyManager
        self.downloadManager = downloadManager
        self.tabManager = tabManager
        self.isWebViewReady = false
        self.setupBrowserPageDelegate(for: page)
        self.applySavedZoomForCurrentURL(force: true)
        self.syncBackgroundColorFromHex()
        self.isWebViewReady = true
    }

    func attachExistingBrowserPage(
        _ page: BrowserPage,
        historyManager: HistoryManager,
        downloadManager: DownloadManager,
        tabManager: TabManager,
        isPrivate: Bool
    ) {
        if browserPage != nil { return }

        if passwordCoordinator == nil {
            passwordCoordinator = PasswordAutofillCoordinator(tab: self)
        }

        self.isPrivate = isPrivate
        self.browserPage = page
        self.historyManager = historyManager
        self.downloadManager = downloadManager
        self.tabManager = tabManager
        self.setupBrowserPageDelegate(for: page)
        self.applySavedZoomForCurrentURL(force: true)
        self.syncBackgroundColorFromHex()
        self.isWebViewReady = true
    }

    // MARK: - Page Zoom

    func setPageZoom(_ zoom: CGFloat, persistForHost: Bool = true) {
        let clamped = BrowserPage.clampPageZoom(zoom)
        if abs(pageZoom - clamped) > 0.001 {
            pageZoom = clamped
        }
        browserPage?.setPageZoom(clamped)
        if persistForHost, !isPrivate {
            SettingsStore.shared.setSiteZoomLevel(clamped, for: browserPage?.currentURL ?? url)
        }
    }

    func zoomIn() {
        let current = browserPage?.pageZoom ?? pageZoom
        setPageZoom(BrowserPage.nextZoomIn(from: current))
    }

    func zoomOut() {
        let current = browserPage?.pageZoom ?? pageZoom
        setPageZoom(BrowserPage.nextZoomOut(from: current))
    }

    func resetPageZoom() {
        setPageZoom(1.0)
    }

    func applySavedZoomForCurrentURL(force: Bool = false) {
        let activeURL = browserPage?.currentURL ?? url
        let host = PasswordManagerService.normalizedHost(from: activeURL)
        guard force || host != lastAppliedZoomHost else { return }
        lastAppliedZoomHost = host

        let savedZoom: CGFloat = isPrivate ? 1.0 : SettingsStore.shared.siteZoomLevel(for: activeURL)
        if abs(pageZoom - savedZoom) > 0.001 {
            pageZoom = savedZoom
        }
        browserPage?.setPageZoom(savedZoom)
    }

    func stopMedia(completed: @escaping () -> Void) {
        guard let page = browserPage else {
            completed()
            return
        }

        var didFinish = false
        let finalize: () -> Void = { [weak self] in
            guard !didFinish else { return }
            didFinish = true
            let view = page.contentView
            if let host = view.superview as? BrowserPageHostView {
                host.detach(contentView: view)
            }
            page.teardown()
            if self?.browserPage === page {
                self?.browserPage = nil
                self?.pageDelegate = nil
            }
            completed()
        }

        // Skip CDP/JS roundtrip on tabs not playing media (avoids attaching DevTools to closing
        // OAuth popups and eliminates up to 300ms teardown stalls).
        guard isPlayingMedia else {
            finalize()
            return
        }

        // Guarantee teardown even if the WebContent process is hung or unresponsive
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: finalize)

        let js = """
        document.querySelectorAll('video, audio').forEach(el => {
            try {
                el.pause();
                el.src = '';
                el.load();
            } catch (e) {}
        });
        """
        page.evaluateJavaScript(js) { _, _ in
            page.closeMediaPresentations {
                DispatchQueue.main.async(execute: finalize)
            }
        }
    }

    func loadURL(_ urlString: String) {
        lastAccessedAt = Date()
        let input = urlString.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1) Try to construct a direct URL (has scheme or valid domain+TLD/IP)
        if let directURL = constructURL(from: input) {
            browserPage?.load(URLRequest(url: directURL))
            return
        }

        // 2) Otherwise, treat as a search query using the selected search engine
        let searchEngineService = SearchEngineService()
        if let engine = searchEngineService.getDefaultSearchEngine(for: self.container.id),
           let searchURL = searchEngineService.createSearchURL(for: engine, query: input)
        {
            browserPage?.load(URLRequest(url: searchURL))
            return
        }

        // 3) Fallback to Google if for some reason engine lookup fails
        if let fallbackURL = URL(string: "https://www.google.com/search?ie=UTF-8&oe=UTF-8&q="
            + (input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        ) {
            browserPage?.load(URLRequest(url: fallbackURL))
        }
    }

    func destroyWebView() {
        headerColorWorkItem?.cancel()
        headerColorWorkItem = nil
        if let view = browserPage?.contentView, let host = view.superview as? BrowserPageHostView {
            host.detach(contentView: view)
        }
        browserPage?.teardown()
        browserPage = nil
        pageDelegate = nil
        isWebViewReady = false
        isLoading = false
        navigationState.update(isLoading: false, canGoBack: false, canGoForward: false)
        hoveredLinkURL = nil
        Task { @MainActor in
            AgentActivityTracker.shared.handleTabWebViewDestroyed(tabID: id)
        }
    }

    func setNavigationError(_ error: Error, for url: URL?) {
        DispatchQueue.main.async {
            self.hasNavigationError = true
            self.navigationError = error
            self.failedURL = url
        }
    }

    func clearNavigationError() {
        let clear = {
            guard self.hasNavigationError || self.navigationError != nil || self.failedURL != nil else {
                return
            }
            self.hasNavigationError = false
            self.navigationError = nil
            self.failedURL = nil
        }
        if Thread.isMainThread {
            clear()
        } else {
            DispatchQueue.main.async(execute: clear)
        }
    }

    func retryNavigation() {
        // Don't clear error state immediately - let onStart callback handle it
        // This prevents showing white background before navigation begins
        if let url = failedURL {
            let request = URLRequest(url: url)
            browserPage?.load(request)
        }
    }

    func continueToInsecureSite() {
        let url = failedURL ?? self.url
        guard let host = url.host else { return }
        browserPage?.bypassSSL(for: host)
        clearNavigationError()
        browserPage?.load(URLRequest(url: url))
    }

    var canGoBack: Bool {
        browserPage?.canGoBack ?? false
    }

    var canGoForward: Bool {
        browserPage?.canGoForward ?? false
    }

    var currentPageURL: URL? {
        browserPage?.currentURL
    }

    var pageWindow: NSWindow? {
        browserPage?.window
    }

    func reload() {
        lastAccessedAt = Date()
        if browserPage == nil, let tabManager, let historyManager, let downloadManager {
            restoreTransientState(
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: tabManager,
                isPrivate: isPrivate
            )
            return
        }
        let isRetryFromError = hasNavigationError
        let retryTarget = failedURL ?? url
        if isRetryFromError {
            clearNavigationError()
        }
        isLoading = true
        loadingProgress = 10.0
        navigationState.update(isLoading: true, canGoBack: canGoBack, canGoForward: canGoForward)

        let performReload: () -> Void = { [weak self] in
            guard let self else { return }
            if isRetryFromError {
                self.browserPage?.load(URLRequest(url: retryTarget))
            } else {
                self.browserPage?.reload()
            }
        }

        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        if envSettings.isIsolationEnabled,
           envSettings.proxyBinding.requiresSingBox,
           SingBoxManager.shared.runningPortIfMatching(
               for: container.id,
               binding: envSettings.proxyBinding,
               savedProxies: SettingsStore.shared.savedProxies
           ) == nil
        {
            let profile = BrowserEngine.shared.makeProfile(
                identifier: container.id,
                isPrivate: isPrivate || container.isEphemeral || envSettings.isEphemeral
            )
            profile.applyEnvironmentProxyAsync(
                envSettings,
                savedProxies: SettingsStore.shared.savedProxies
            ) {
                DispatchQueue.main.async(execute: performReload)
            }
            return
        }
        performReload()
    }

    func refreshBrowserPageForPrivacySettings(reloadAfterApplying: Bool = false) {
        guard isWebViewReady,
              let page = browserPage,
              let historyManager,
              let downloadManager,
              let tabManager
        else {
            return
        }

        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let privacySettings = SettingsStore.shared.privacySettings(for: container.id)
        let effectivePrivate = isPrivate || container.isEphemeral || envSettings.isEphemeral

        // Recreate WebView whenever ephemeral/private storage mode itself changed compared to the live page
        if effectivePrivate != page.isPrivate {
            self.isPrivate = effectivePrivate
            destroyWebView()
            restoreTransientState(
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: tabManager,
                isPrivate: effectivePrivate
            )
            return
        }

        let profile = BrowserEngine.shared.makeProfile(
            identifier: container.id,
            isPrivate: effectivePrivate
        )
        let privacyScripts = envSettings.isIsolationEnabled
            ? []
            : BrowserPrivacyService.privacyScripts(for: privacySettings)
        let userScripts = LinoBrowserScripts.userScripts()
            + privacyScripts
            + BrowserEnvironmentScriptBuilder.userScripts(for: envSettings)
        let effectiveUA = envSettings.effectivePreset?.userAgent ?? MacDevicePreset.defaultSafariUA

        page.applyUpdatedConfiguration(
            profile: profile,
            userScripts: userScripts,
            environmentSettings: envSettings,
            userAgent: effectiveUA
        ) { [weak self] in
            guard reloadAfterApplying, let self else { return }
            self.reload()
        }
    }

    func evaluateJavaScript(_ script: String, completion: ((Any?, Error?) -> Void)? = nil) {
        browserPage?.evaluateJavaScript(script, completion: completion)
    }

    func takeSnapshot(
        configuration: BrowserSnapshotConfiguration,
        completion: @escaping (NSImage?, Error?) -> Void
    ) {
        browserPage?.takeSnapshot(configuration: configuration, completion: completion)
    }
}

extension FileManager {
    var faviconDirectory: URL {
        let dir = urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Favicons")
        if !fileExists(atPath: dir.path) {
            try? createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
}

extension NSColor {
    convenience init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)

        // swiftlint:disable:next identifier_name
        let r, g, b, a: Double
        switch hex.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255
            g = Double((int >> 8) & 0xFF) / 255
            b = Double(int & 0xFF) / 255
            a = 1.0
        case 8:
            r = Double((int >> 24) & 0xFF) / 255
            g = Double((int >> 16) & 0xFF) / 255
            b = Double((int >> 8) & 0xFF) / 255
            a = Double(int & 0xFF) / 255
        default:
            return nil
        }

        self.init(calibratedRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    func toHex() -> String? {
        guard let color = usingColorSpace(.deviceRGB) else { return nil }
        // swiftlint:disable:next identifier_name
        let r = Int(color.redComponent * 255)
        // swiftlint:disable:next identifier_name
        let g = Int(color.greenComponent * 255)
        // swiftlint:disable:next identifier_name
        let b = Int(color.blueComponent * 255)
        // swiftlint:disable:next identifier_name
        let a = Int(color.alphaComponent * 255)

        return a < 255
            ? String(format: "#%02X%02X%02X%02X", r, g, b, a)
            : String(format: "#%02X%02X%02X", r, g, b)
    }
}
