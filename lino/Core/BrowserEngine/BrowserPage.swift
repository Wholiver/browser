import AppKit
import Combine
import Foundation
@preconcurrency import WebKit

enum BrowserNavigationReadiness {
    case interactive
    case load
}

enum AgentRuntimeScriptStore {
    static let readyMessageName = "__linoAgentReady"
    private static let lock = NSLock()
    private static var cachedSource: String?

    static func precompile() {
        _ = runtimeSource()
    }

    static func runtimeSource() -> String? {
        lock.lock()
        if let cachedSource {
            lock.unlock()
            return cachedSource
        }
        lock.unlock()

        guard let url = Bundle.main.url(forResource: "agent-runtime", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8)
        else {
            return nil
        }
        lock.lock()
        cachedSource = source
        lock.unlock()
        return source
    }

    static func domReadyScriptSource() -> String {
        """
        (function(){
            try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(readyMessageName)) {
                    window.webkit.messageHandlers.\(readyMessageName).postMessage(location.href || '');
                }
            } catch (_) {}
        })();
        """
    }
}

/// Prevents `WKUserContentController` from strongly retaining `BrowserPage`.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: BrowserPage?

    init(target: BrowserPage) {
        self.target = target
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handleScriptMessage(message)
    }
}

/// Prevents `WKUserContentController` from strongly retaining `BrowserPage` for reply-capable autofill handlers.
private final class WeakScriptMessageHandlerWithReply: NSObject, WKScriptMessageHandlerWithReply {
    weak var target: BrowserPage?

    init(target: BrowserPage) {
        self.target = target
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard let target else {
            replyHandler("{}", nil)
            return
        }
        target.handleAutofillScriptMessage(message, replyHandler: replyHandler)
    }
}

private final class WeakBrowserPageBox {
    weak var page: BrowserPage?
    init(_ page: BrowserPage) {
        self.page = page
    }
}

/// Custom `WKWebView` subclass that provides lightweight horizontal back/forward trackpad
/// navigation gestures without enabling `WKWebView.allowsBackForwardNavigationGestures`,
/// avoiding WebKit's synchronous `recordAutomaticNavigationSnapshot()` (`_CGSHWCaptureWindowListToIOSurface`
/// + `Metal waitUntilScheduled`) main-thread stalls (~70-85 ms) on every SPA `history.pushState`.
private final class LinoWKWebView: WKWebView {
    var handlesBackForwardSwipeGestures = true
    private var horizontalSwipeAccumX: CGFloat = 0
    private var horizontalSwipeAccumY: CGFloat = 0
    private var trackingHorizontalSwipe = false

    override func swipe(with event: NSEvent) {
        guard handlesBackForwardSwipeGestures else {
            super.swipe(with: event)
            return
        }
        if event.deltaX > 0, canGoBack {
            goBack()
        } else if event.deltaX < 0, canGoForward {
            goForward()
        } else {
            super.swipe(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        guard handlesBackForwardSwipeGestures,
              NSEvent.isSwipeTrackingFromScrollEventsEnabled,
              event.hasPreciseScrollingDeltas
        else {
            return
        }

        switch event.phase {
        case .began:
            trackingHorizontalSwipe = true
            horizontalSwipeAccumX = event.scrollingDeltaX
            horizontalSwipeAccumY = event.scrollingDeltaY
        case .changed:
            guard trackingHorizontalSwipe else { return }
            horizontalSwipeAccumX += event.scrollingDeltaX
            horizontalSwipeAccumY += event.scrollingDeltaY
            if abs(horizontalSwipeAccumY) > 40 && abs(horizontalSwipeAccumY) > abs(horizontalSwipeAccumX) {
                trackingHorizontalSwipe = false
            }
        case .ended:
            guard trackingHorizontalSwipe else { return }
            trackingHorizontalSwipe = false
            let dx = horizontalSwipeAccumX
            let dy = horizontalSwipeAccumY
            horizontalSwipeAccumX = 0
            horizontalSwipeAccumY = 0

            guard abs(dx) >= 120, abs(dx) > abs(dy) * 2.2 else { return }
            let wantsBack = dx > 0
            guard wantsBack ? canGoBack : canGoForward else { return }
            // Only navigate if the document itself is at the corresponding horizontal scroll edge.
            evaluateJavaScript(
                "(function(){var e=document.scrollingElement||document.documentElement;if(!e)return 0;return \(wantsBack ? "e.scrollLeft" : "Math.max(0,e.scrollWidth-e.clientWidth-e.scrollLeft)");})()"
            ) { [weak self] result, _ in
                guard let self else { return }
                let remaining = (result as? NSNumber)?.doubleValue ?? 0
                guard remaining <= 2 else { return }
                if wantsBack {
                    self.goBack()
                } else {
                    self.goForward()
                }
            }
        case .cancelled:
            trackingHorizontalSwipe = false
            horizontalSwipeAccumX = 0
            horizontalSwipeAccumY = 0
        default:
            break
        }
    }
}

final class BrowserPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let agentWorldName = "lino.agent"
    static let agentWorld = WKContentWorld.world(name: agentWorldName)
    static let autofillWorldName = "lino.autofill"
    static let autofillWorld = WKContentWorld.world(name: autofillWorldName)
    static let minimumPageZoom: CGFloat = 0.25
    static let maximumPageZoom: CGFloat = 4.0
    static let zoomSteps: [CGFloat] = [
        0.25, 0.33, 0.50, 0.67, 0.75, 0.80, 0.90,
        1.00,
        1.10, 1.25, 1.50, 1.75, 2.00, 2.50, 3.00, 4.00
    ]
    private static let pageRegistryLock = NSLock()
    private static var pagesByWebViewID: [ObjectIdentifier: WeakBrowserPageBox] = [:]

    weak var delegate: BrowserPageDelegate?

    private let spaceID: UUID
    private let profile: BrowserEngineProfile
    private var pageConfiguration: BrowserPageConfiguration
    private let webView: WKWebView
    private let ownsUserContentController: Bool
    private let autofillSecret = UUID().uuidString
    private var registeredMessageNames: [String] = []
    private var registeredAutofillMessageNames: [String] = []
    private var hasRegisteredAgentReadyHandler = false
    private var acceptLanguageHeader: String?
    private var originalURL: URL?
    private(set) var lastCommittedURL: URL?
    private(set) var isDownloadNavigation = false
    private(set) var sslBypassedHosts: Set<String> = []
    private var isReadyForNavigation = false
    private var pendingLoadRequest: URLRequest?
    private var pendingReload = false
    private var navigationWaiters: [UUID: (Swift.Result<URL?, Error>) -> Void] = [:]
    private var domReadyWaiters: [UUID: (Swift.Result<URL?, Error>) -> Void] = [:]
    private var isDOMReadyForCurrentNav = false
    private var isLiteRuleListDesired = false
    private var hasInstalledAgentRuntime = false
    private var currentAdBlockURL: URL?
    private var lastAppliedAdBlockBypass: Bool?
    private var lastAppliedAdBlockFingerprint: String?
    private var hasInstalledInitialUserScripts = false
    private var cachedPageUserScripts: [WKUserScript] = []
    private var cachedAutofillUserScript: WKUserScript?
    private var cachedAgentUserScripts: [WKUserScript] = []
    private var contentRuleListGeneration: UInt64 = 0
    private var titleObservation: NSKeyValueObservation?
    private var loadingObservation: NSKeyValueObservation?
    private var canGoBackObservation: NSKeyValueObservation?
    private var canGoForwardObservation: NSKeyValueObservation?
    private var pinchZoomPreferenceCancellable: AnyCancellable?

    // Find-in-page state
    private var activeFindQuery: String = ""
    private var activeFindTotalMatches: Int = 0
    private var activeFindOrdinal: Int = 0
    var onFindResult: ((Int, Int, Bool) -> Void)?

    var isPrivate: Bool {
        profile.isPrivate
    }

    var customUserAgent: String? {
        webView.customUserAgent
    }

    init(
        profile: BrowserEngineProfile,
        configuration: BrowserPageConfiguration,
        delegate: BrowserPageDelegate?,
        existingWebView: WKWebView? = nil,
        initialURL: URL? = nil,
        initialLiteMode: Bool = false
    ) {
        self.spaceID = profile.identifier
        self.profile = profile
        self.pageConfiguration = configuration
        self.delegate = delegate
        self.acceptLanguageHeader = Self.buildAcceptLanguageHeader(from: configuration.environmentSettings)
        self.ownsUserContentController = (existingWebView == nil)
        self.isLiteRuleListDesired = initialLiteMode

        if let existingWebView {
            self.webView = existingWebView
        } else {
            let webConfiguration = WKWebViewConfiguration()
            webConfiguration.websiteDataStore = profile.dataStore
            webConfiguration.processPool = BrowserEngine.shared.processPool(isPrivate: profile.isPrivate)
            webConfiguration.applicationNameForUserAgent = MacDevicePreset.safariApplicationNameForUserAgent
            webConfiguration.allowsAirPlayForMediaPlayback = configuration.allowsAirPlayForMediaPlayback
            webConfiguration.upgradeKnownHostsToHTTPS = true
            webConfiguration.preferences.setValue(
                configuration.allowsInspectableDebugging,
                forKey: "developerExtrasEnabled"
            )
            webConfiguration.preferences.setValue(
                configuration.allowsPictureInPicture,
                forKey: "allowsPictureInPictureMediaPlayback"
            )
            webConfiguration.preferences.javaScriptCanOpenWindowsAutomatically =
                configuration.allowsJavaScriptWindowsAutomatically
            webConfiguration.preferences.isElementFullscreenEnabled = true
            webConfiguration.preferences.isSiteSpecificQuirksModeEnabled = true
            webConfiguration.preferences.inactiveSchedulingPolicy = .throttle
            webConfiguration.mediaTypesRequiringUserActionForPlayback =
                configuration.mediaPlaybackRequiresUserAction ? .all : []

            let webpagePreferences = WKWebpagePreferences()
            webpagePreferences.allowsContentJavaScript = configuration.allowsJavaScript
            webConfiguration.defaultWebpagePreferences = webpagePreferences

            let contentController = WKUserContentController()
            webConfiguration.userContentController = contentController

            let createdWebView = LinoWKWebView(frame: .zero, configuration: webConfiguration)
            createdWebView.handlesBackForwardSwipeGestures = configuration.allowsBackForwardNavigationGestures
            createdWebView.customUserAgent = (configuration.userAgent?.isEmpty == false)
                ? configuration.userAgent
                : MacDevicePreset.defaultSafariUA
            self.webView = createdWebView
        }

        super.init()

        Self.registerPage(self, for: webView)

        if ownsUserContentController {
            let contentController = webView.configuration.userContentController
            let weakHandler = WeakScriptMessageHandler(target: self)
            for messageName in configuration.scriptMessageNames {
                contentController.add(weakHandler, name: messageName)
                registeredMessageNames.append(messageName)
            }
            let weakAutofillHandler = WeakScriptMessageHandlerWithReply(target: self)
            for messageName in DuckDuckGoAutofillScriptBuilder.messageHandlerNames {
                contentController.addScriptMessageHandler(
                    weakAutofillHandler,
                    contentWorld: Self.autofillWorld,
                    name: messageName
                )
                registeredAutofillMessageNames.append(messageName)
            }
            self.currentAdBlockURL = initialURL
            self.lastAppliedAdBlockBypass = !configuration.privacySettings.adBlock.enabled
                || configuration.privacySettings.adBlock.isDomainAllowed(for: initialURL)
            rebuildUserScripts(on: contentController, targetURL: initialURL, forceRebuildStatic: true)
        } else if webView.customUserAgent == nil || webView.customUserAgent?.isEmpty == true {
            webView.customUserAgent = (configuration.userAgent?.isEmpty == false)
                ? configuration.userAgent
                : MacDevicePreset.defaultSafariUA
        }

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsMagnification = SettingsStore.shared.pinchToZoomPageEnabled
        // Keep WebKit's built-in gesture snapshotting disabled so SPA `history.pushState`
        // navigations never block the main thread in `_CGSHWCaptureWindowListToIOSurface`;
        // `LinoWKWebView` provides lightweight zero-snapshot trackpad swipe navigation instead.
        webView.allowsBackForwardNavigationGestures = false
        if let linoWebView = webView as? LinoWKWebView {
            linoWebView.handlesBackForwardSwipeGestures = configuration.allowsBackForwardNavigationGestures
        }
        webView.wantsLayer = true
        webView.isInspectable = configuration.allowsInspectableDebugging
        if let layer = webView.layer {
            layer.isOpaque = true
        }
        applyUnderPageBackgroundColor(isDark: Self.isEffectiveDarkAppearance(for: webView))

        pinchZoomPreferenceCancellable = SettingsStore.shared.$pinchToZoomPageEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] allowed in
                self?.setAllowsMagnification(allowed)
            }

        installKVOObservers()

        if existingWebView != nil {
            self.isReadyForNavigation = true
            return
        }

        profile.applyAcceptLanguages(acceptLanguageHeader)

        let savedProxies = SettingsStore.shared.savedProxies
        let contentController = webView.configuration.userContentController
        let profileReady = profile.canNavigateImmediately(
            for: configuration.environmentSettings,
            privacySettings: configuration.privacySettings
        )
        let rulesNeedAsync: Bool
        if !BrowserPrivacyService.shared.needsContentRuleLists(
            for: configuration.privacySettings,
            liteMode: isLiteRuleListDesired
        ) {
            rulesNeedAsync = false
        } else if Thread.isMainThread,
                  MainActor.assumeIsolated({
                      BrowserPrivacyService.shared.applyCachedContentRuleListsIfReady(
                          to: contentController,
                          privacySettings: configuration.privacySettings,
                          url: initialURL,
                          liteMode: isLiteRuleListDesired
                      )
                  })
        {
            rulesNeedAsync = false
        } else {
            rulesNeedAsync = true
        }

        if profileReady && !rulesNeedAsync {
            self.isReadyForNavigation = true
            if let initialURL {
                load(URLRequest(url: initialURL))
            }
            return
        }

        if let initialURL {
            load(URLRequest(url: initialURL))
        }

        var proxyDone = false
        var privacyDone = false
        var rulesDone = !rulesNeedAsync
        let markReadyIfAllDone: () -> Void = { [weak self] in
            guard proxyDone, privacyDone, rulesDone, let self else { return }
            if !self.isReadyForNavigation {
                self.isReadyForNavigation = true
                self.flushPendingNavigationIfNeeded()
            }
        }

        profile.applyEnvironmentProxyAsync(
            configuration.environmentSettings,
            savedProxies: savedProxies
        ) {
            proxyDone = true
            markReadyIfAllDone()
        }

        profile.applyCookiePolicyIfNeeded(configuration.privacySettings.cookiesPolicy) {
            privacyDone = true
            markReadyIfAllDone()
        }

        if rulesNeedAsync {
            let initialRulesGeneration = nextContentRuleListGeneration()
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: contentController,
                privacySettings: configuration.privacySettings,
                url: initialURL,
                liteMode: isLiteRuleListDesired,
                shouldApply: { [weak self] in
                    self?.contentRuleListGeneration == initialRulesGeneration
                }
            ) {
                rulesDone = true
                markReadyIfAllDone()
            }
            // Do not stall initial page loads for seconds during one-time cold rule compilation:
            // warm disk lookups finish in ~5-15ms well within this window, while cold compiles still
            // attach as soon as they complete.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if !rulesDone {
                    rulesDone = true
                    markReadyIfAllDone()
                }
            }
        }
    }

    deinit {
        Self.unregisterPage(for: webView)
        titleObservation?.invalidate()
        loadingObservation?.invalidate()
        canGoBackObservation?.invalidate()
        canGoForwardObservation?.invalidate()
        pinchZoomPreferenceCancellable?.cancel()
        if ownsUserContentController {
            let controller = webView.configuration.userContentController
            for name in registeredMessageNames {
                controller.removeScriptMessageHandler(forName: name)
            }
            for name in registeredAutofillMessageNames {
                controller.removeScriptMessageHandler(forName: name, contentWorld: Self.autofillWorld)
            }
            if hasRegisteredAgentReadyHandler {
                controller.removeScriptMessageHandler(
                    forName: AgentRuntimeScriptStore.readyMessageName,
                    contentWorld: Self.agentWorld
                )
            }
        }
    }

    private static func registerPage(_ page: BrowserPage, for webView: WKWebView) {
        pageRegistryLock.lock()
        pagesByWebViewID[ObjectIdentifier(webView)] = WeakBrowserPageBox(page)
        pagesByWebViewID = pagesByWebViewID.filter { $0.value.page != nil }
        pageRegistryLock.unlock()
    }

    private static func unregisterPage(for webView: WKWebView) {
        pageRegistryLock.lock()
        pagesByWebViewID.removeValue(forKey: ObjectIdentifier(webView))
        pageRegistryLock.unlock()
    }

    private static func page(for webView: WKWebView) -> BrowserPage? {
        pageRegistryLock.lock()
        let found = pagesByWebViewID[ObjectIdentifier(webView)]?.page
        pageRegistryLock.unlock()
        return found
    }

    private static func isEffectiveDarkAppearance(for view: NSView) -> Bool {
        let appearance = view.window?.effectiveAppearance ?? NSApp?.effectiveAppearance ?? view.effectiveAppearance
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    func applyUnderPageBackgroundColor(isDark: Bool) {
        let color = isDark
            ? NSColor(srgbRed: 15.0 / 255.0, green: 14.0 / 255.0, blue: 14.0 / 255.0, alpha: 1.0)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        if webView.underPageBackgroundColor != color {
            webView.underPageBackgroundColor = color
        }
    }

    private func installKVOObservers() {
        titleObservation = webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
            guard let self, let title = webView.title, !title.isEmpty else { return }
            self.emitNavigationEvent(
                phase: .titleUpdated,
                url: webView.url,
                title: title,
                progress: webView.estimatedProgress * 100.0,
                isLoading: webView.isLoading
            )
        }

        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
            guard let self else { return }
            self.emitNavigationEvent(
                phase: .stateUpdated,
                url: webView.url,
                title: webView.title,
                progress: webView.estimatedProgress * 100.0,
                isLoading: webView.isLoading
            )
        }

        canGoBackObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
            guard let self else { return }
            self.emitNavigationEvent(
                phase: .stateUpdated,
                url: webView.url,
                title: webView.title,
                progress: webView.estimatedProgress * 100.0,
                isLoading: webView.isLoading
            )
        }

        canGoForwardObservation = webView.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
            guard let self else { return }
            self.emitNavigationEvent(
                phase: .stateUpdated,
                url: webView.url,
                title: webView.title,
                progress: webView.estimatedProgress * 100.0,
                isLoading: webView.isLoading
            )
        }
    }

    private func buildStaticPageUserScripts(_ scripts: [BrowserUserScript]) -> [WKUserScript] {
        scripts.map { script in
            WKUserScript(
                source: script.source,
                injectionTime: mapInjectionTime(script.injectionTime),
                forMainFrameOnly: script.forMainFrameOnly,
                in: .page
            )
        }
    }

    private func ensureCachedAgentUserScripts(on contentController: WKUserContentController) -> [WKUserScript] {
        let agentWorld = Self.agentWorld
        if !hasRegisteredAgentReadyHandler {
            let weakHandler = WeakScriptMessageHandler(target: self)
            contentController.add(weakHandler, contentWorld: agentWorld, name: AgentRuntimeScriptStore.readyMessageName)
            hasRegisteredAgentReadyHandler = true
        }
        if !cachedAgentUserScripts.isEmpty {
            return cachedAgentUserScripts
        }
        var built: [WKUserScript] = []
        if let runtimeSource = AgentRuntimeScriptStore.runtimeSource() {
            built.append(
                WKUserScript(
                    source: runtimeSource,
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true,
                    in: agentWorld
                )
            )
        }
        built.append(
            WKUserScript(
                source: AgentRuntimeScriptStore.domReadyScriptSource(),
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true,
                in: agentWorld
            )
        )
        cachedAgentUserScripts = built
        return built
    }

    private func installAgentUserScripts(on contentController: WKUserContentController) {
        for script in ensureCachedAgentUserScripts(on: contentController) {
            contentController.addUserScript(script)
        }
    }

    private static func buildAcceptLanguageHeader(from settings: SpaceEnvironmentSettings) -> String? {
        guard let langs = settings.effectiveLanguages, !langs.isEmpty else { return nil }
        return langs.enumerated().map { idx, lang in
            idx == 0 ? lang : "\(lang);q=\(String(format: "%.1f", max(0.1, 1.0 - Double(idx) * 0.1)))"
        }.joined(separator: ", ")
    }

    private func nextContentRuleListGeneration() -> UInt64 {
        contentRuleListGeneration &+= 1
        return contentRuleListGeneration
    }

    private func buildAutofillUserScript() -> WKUserScript? {
        let settings = SettingsStore.shared
        let isEnabled = settings.passwordsEnabled
            && (settings.passwordAutofillEnabled || settings.passwordSavePromptsEnabled)
            && !isPrivate
        guard isEnabled else {
            return nil
        }
        // Inject only the ~1 KB sentinel script into pages/iframes; the 804 KB DuckDuckGo runtime
        // is evaluated on demand via `linoRequestAutofillRuntime` only when a frame has login fields
        // or the user focuses an eligible input.
        let loaderSource = DuckDuckGoAutofillScriptBuilder.buildLoaderScript(secret: autofillSecret)
        return WKUserScript(
            source: loaderSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: Self.autofillWorld
        )
    }

    private func buildAutofillRuntimeSource() -> String? {
        let settings = SettingsStore.shared
        guard settings.passwordsEnabled, !isPrivate else {
            return nil
        }
        return DuckDuckGoAutofillScriptBuilder.buildScript(
            secret: autofillSecret,
            isEnabled: true,
            isAutofillEnabled: settings.passwordAutofillEnabled,
            isSaveEnabled: settings.passwordSavePromptsEnabled
        )
    }

    private func rebuildUserScripts(
        on contentController: WKUserContentController,
        targetURL: URL?,
        forceRebuildStatic: Bool = false
    ) {
        if forceRebuildStatic || !hasInstalledInitialUserScripts {
            cachedPageUserScripts = buildStaticPageUserScripts(pageConfiguration.userScripts)
            cachedAutofillUserScript = buildAutofillUserScript()
        }

        let nextAdvanced = targetURL.flatMap {
            AdBlockEngine.shared.makeAdvancedUserScripts(
                for: $0,
                privacySettings: pageConfiguration.privacySettings
            )
        }
        let nextFingerprint = nextAdvanced?.fingerprint

        // Fast path: skip removeAllUserScripts() + XPC re-upload whenever the effective script set is unchanged.
        if hasInstalledInitialUserScripts,
           !forceRebuildStatic,
           nextFingerprint == lastAppliedAdBlockFingerprint
        {
            return
        }

        lastAppliedAdBlockFingerprint = nextFingerprint
        hasInstalledInitialUserScripts = true

        contentController.removeAllUserScripts()
        for script in cachedPageUserScripts {
            contentController.addUserScript(script)
        }
        if let autofillScript = cachedAutofillUserScript {
            contentController.addUserScript(autofillScript)
        }
        if let advancedScripts = nextAdvanced?.scripts {
            for script in advancedScripts {
                contentController.addUserScript(script)
            }
        }
        if hasInstalledAgentRuntime {
            installAgentUserScripts(on: contentController)
        }
    }

    /// Hot-swaps user scripts, UA, privacy rule lists, and proxy settings on a live WKWebView.
    func applyUpdatedConfiguration(
        profile: BrowserEngineProfile,
        userScripts: [BrowserUserScript],
        environmentSettings: SpaceEnvironmentSettings,
        userAgent: String?,
        completion: (() -> Void)? = nil
    ) {
        let privacySettings = SettingsStore.shared.privacySettings(for: profile.identifier)
        let inspectable = SettingsStore.shared.webInspectorEnabled
        acceptLanguageHeader = Self.buildAcceptLanguageHeader(from: environmentSettings)

        let effectiveUA = (userAgent?.isEmpty == false) ? userAgent : pageConfiguration.userAgent

        pageConfiguration = BrowserPageConfiguration(
            userAgent: effectiveUA,
            allowsPictureInPicture: pageConfiguration.allowsPictureInPicture,
            allowsJavaScript: pageConfiguration.allowsJavaScript,
            allowsJavaScriptWindowsAutomatically: pageConfiguration.allowsJavaScriptWindowsAutomatically,
            allowsAirPlayForMediaPlayback: pageConfiguration.allowsAirPlayForMediaPlayback,
            allowsInspectableDebugging: inspectable,
            allowsBackForwardNavigationGestures: pageConfiguration.allowsBackForwardNavigationGestures,
            mediaPlaybackRequiresUserAction: pageConfiguration.mediaPlaybackRequiresUserAction,
            scriptMessageNames: pageConfiguration.scriptMessageNames,
            userScripts: userScripts,
            privacySettings: privacySettings,
            environmentSettings: environmentSettings
        )

        webView.customUserAgent = effectiveUA
        webView.isInspectable = inspectable
        webView.configuration.preferences.setValue(inspectable, forKey: "developerExtrasEnabled")

        let activeURL = currentURL ?? currentAdBlockURL
        let group = DispatchGroup()
        if ownsUserContentController {
            let contentController = webView.configuration.userContentController
            rebuildUserScripts(on: contentController, targetURL: activeURL, forceRebuildStatic: true)
            lastAppliedAdBlockBypass = !privacySettings.adBlock.enabled
                || privacySettings.adBlock.isDomainAllowed(for: activeURL)
            group.enter()
            let rulesGen = nextContentRuleListGeneration()
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: contentController,
                privacySettings: privacySettings,
                url: activeURL,
                liteMode: isLiteRuleListDesired,
                shouldApply: { [weak self] in
                    self?.contentRuleListGeneration == rulesGen
                }
            ) {
                group.leave()
            }
        }

        profile.applyAcceptLanguages(acceptLanguageHeader)
        group.enter()
        profile.applyCookiePolicyIfNeeded(privacySettings.cookiesPolicy) {
            group.leave()
        }
        group.enter()
        profile.applyEnvironmentProxyAsync(
            environmentSettings,
            savedProxies: SettingsStore.shared.savedProxies
        ) {
            group.leave()
        }

        if let completion {
            group.notify(queue: .main, execute: completion)
        }
    }

    var contentView: NSView {
        webView
    }

    var window: NSWindow? {
        webView.window
    }

    var currentURL: URL? {
        webView.url
    }

    var title: String? {
        webView.title
    }

    var canGoBack: Bool {
        webView.canGoBack
    }

    var canGoForward: Bool {
        webView.canGoForward
    }

    var isLoading: Bool {
        webView.isLoading
    }

    var estimatedProgress: Double {
        webView.estimatedProgress
    }

    var pageZoom: CGFloat {
        webView.pageZoom
    }

    var allowsMagnification: Bool {
        webView.allowsMagnification
    }

    var magnification: CGFloat {
        webView.magnification
    }

    func setPageZoom(_ zoom: CGFloat) {
        let clamped = Self.clampPageZoom(zoom)
        webView.pageZoom = clamped
        if !webView.allowsMagnification, webView.magnification != 1.0 {
            webView.magnification = 1.0
        }
    }

    func setAllowsMagnification(_ allowed: Bool) {
        webView.allowsMagnification = allowed
        if !allowed, webView.magnification != 1.0 {
            webView.magnification = 1.0
        }
    }

    static func clampPageZoom(_ zoom: CGFloat) -> CGFloat {
        let bounded = min(maximumPageZoom, max(minimumPageZoom, zoom))
        return (bounded * 100.0).rounded() / 100.0
    }

    static func nextZoomIn(from current: CGFloat) -> CGFloat {
        let clamped = clampPageZoom(current)
        return zoomSteps.first(where: { $0 > clamped + 0.005 }) ?? maximumPageZoom
    }

    static func nextZoomOut(from current: CGFloat) -> CGFloat {
        let clamped = clampPageZoom(current)
        return zoomSteps.last(where: { $0 < clamped - 0.005 }) ?? minimumPageZoom
    }

    func setHidden(_ hidden: Bool) {
        if webView.isHidden != hidden {
            webView.isHidden = hidden
        }
    }

    func openDevTools() {
        webView.isInspectable = true
        webView.configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        let inspectorSelector = NSSelectorFromString("_inspector")
        guard webView.responds(to: inspectorSelector),
              let inspector = webView.perform(inspectorSelector)?.takeUnretainedValue() as? NSObject
        else {
            return
        }
        let showSelector = NSSelectorFromString("show")
        if inspector.responds(to: showSelector) {
            _ = inspector.perform(showSelector)
        }
    }

    func find(text: String, forward: Bool = true, matchCase: Bool = false, findNext: Bool = false) {
        let query = text
        guard !query.isEmpty else {
            stopFinding(clearSelection: true)
            return
        }

        let isNewQuery = !findNext || query != activeFindQuery
        activeFindQuery = query

        let config = WKFindConfiguration()
        config.backwards = !forward
        config.caseSensitive = matchCase
        config.wraps = true

        webView.find(query, configuration: config) { [weak self] result in
            guard let self else { return }
            if !result.matchFound {
                self.activeFindTotalMatches = 0
                self.activeFindOrdinal = 0
                self.onFindResult?(0, 0, true)
                return
            }

            if isNewQuery {
                self.countMatchesInDocument(query: query, matchCase: matchCase) { [weak self] total in
                    guard let self, self.activeFindQuery == query else { return }
                    let resolvedTotal = max(1, total)
                    self.activeFindTotalMatches = resolvedTotal
                    self.activeFindOrdinal = 1
                    self.onFindResult?(resolvedTotal, 1, true)
                }
            } else {
                let total = max(1, self.activeFindTotalMatches)
                let delta = forward ? 1 : -1
                var nextOrdinal = self.activeFindOrdinal + delta
                if nextOrdinal > total {
                    nextOrdinal = 1
                } else if nextOrdinal < 1 {
                    nextOrdinal = total
                }
                self.activeFindOrdinal = nextOrdinal
                self.onFindResult?(total, nextOrdinal, true)
            }
        }
    }

    func stopFinding(clearSelection: Bool = true) {
        activeFindQuery = ""
        activeFindTotalMatches = 0
        activeFindOrdinal = 0
        if clearSelection {
            webView.evaluateJavaScript("window.getSelection && window.getSelection().removeAllRanges();", completionHandler: nil)
        }
        let config = WKFindConfiguration()
        webView.find("", configuration: config) { _ in }
    }

    private func countMatchesInDocument(query: String, matchCase: Bool, completion: @escaping (Int) -> Void) {
        let script = """
        (function(needle, matchCase) {
            try {
                const text = (document.body && document.body.innerText) || '';
                if (!needle || !text) return 0;
                const haystack = matchCase ? text : text.toLowerCase();
                const target = matchCase ? needle : needle.toLowerCase();
                let count = 0;
                let pos = 0;
                while ((pos = haystack.indexOf(target, pos)) !== -1) {
                    count++;
                    pos += target.length;
                }
                return count;
            } catch (_) {
                return 0;
            }
        })(needle, matchCase);
        """
        webView.callAsyncJavaScript(
            script,
            arguments: ["needle": query, "matchCase": matchCase],
            in: nil,
            in: .page
        ) { result in
            switch result {
            case .success(let value):
                completion((value as? NSNumber)?.intValue ?? 0)
            case .failure:
                completion(0)
            }
        }
    }

    func load(_ request: URLRequest) {
        var effectiveRequest = request
        if let acceptLanguageHeader,
           effectiveRequest.value(forHTTPHeaderField: "Accept-Language") == nil
        {
            effectiveRequest.setValue(acceptLanguageHeader, forHTTPHeaderField: "Accept-Language")
        }

        guard isReadyForNavigation else {
            pendingLoadRequest = effectiveRequest
            pendingReload = false
            return
        }

        isDOMReadyForCurrentNav = false
        webView.load(effectiveRequest)
    }

    func reload() {
        isDOMReadyForCurrentNav = false
        guard isReadyForNavigation else {
            if pendingLoadRequest == nil {
                pendingReload = true
            }
            return
        }

        webView.reload()
    }

    func goBack() {
        isDOMReadyForCurrentNav = false
        webView.goBack()
    }

    func goForward() {
        isDOMReadyForCurrentNav = false
        webView.goForward()
    }

    func stopLoading() {
        webView.stopLoading()
    }

    func evaluateJavaScript(_ script: String, completion: ((Any?, Error?) -> Void)? = nil) {
        webView.evaluateJavaScript(script, completionHandler: completion)
    }

    func evaluateAutofillJavaScript(_ script: String, completion: ((Any?, Error?) -> Void)? = nil) {
        webView.evaluateJavaScript(script, in: nil, in: Self.autofillWorld) { result in
            switch result {
            case let .success(value):
                completion?(value, nil)
            case let .failure(error):
                completion?(nil, error)
            }
        }
    }

    @MainActor
    func mouseLocationInWebViewCSSCoordinates() -> CGPoint? {
        guard let window = webView.window else { return nil }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let localPoint = webView.convert(windowPoint, from: nil)
        let yFromTop = webView.isFlipped
            ? localPoint.y
            : (webView.bounds.height - localPoint.y)
        let zoom = max(webView.pageZoom, 0.01)
        return CGPoint(x: localPoint.x / zoom, y: yFromTop / zoom)
    }

    @MainActor
    func ensureOffscreenViewportIfNeeded(size: CGSize = CGSize(width: 1280, height: 800)) {
        if webView.window == nil, webView.bounds.size.width < 1 || webView.bounds.size.height < 1 {
            webView.frame = CGRect(origin: .zero, size: size)
            webView.layoutSubtreeIfNeeded()
        }
    }

    @MainActor
    func callAgentJavaScript(_ functionBody: String, arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(
            functionBody,
            arguments: arguments,
            in: nil,
            contentWorld: Self.agentWorld
        )
    }

    @MainActor
    func callPageJavaScript(_ functionBody: String, arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(
            functionBody,
            arguments: arguments,
            in: nil,
            contentWorld: .page
        )
    }

    func enableInitialLiteMode() {
        guard !isLiteRuleListDesired else { return }
        isLiteRuleListDesired = true
        if ownsUserContentController {
            let rulesGen = nextContentRuleListGeneration()
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: webView.configuration.userContentController,
                privacySettings: pageConfiguration.privacySettings,
                url: currentURL ?? currentAdBlockURL,
                liteMode: true,
                shouldApply: { [weak self] in
                    self?.contentRuleListGeneration == rulesGen
                }
            ) {}
        }
    }

    func ensureAgentRuntimeInstalled() {
        guard !hasInstalledAgentRuntime else { return }
        hasInstalledAgentRuntime = true
        let contentController = webView.configuration.userContentController
        if ownsUserContentController {
            installAgentUserScripts(on: contentController)
        }
        if let source = AgentRuntimeScriptStore.runtimeSource() {
            webView.evaluateJavaScript(source, in: nil, in: Self.agentWorld, completionHandler: nil)
        }
    }

    @MainActor
    func setLiteResourceBlocking(_ enabled: Bool) async {
        isLiteRuleListDesired = enabled
        guard ownsUserContentController else { return }
        let rulesGen = nextContentRuleListGeneration()
        await withCheckedContinuation { continuation in
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: webView.configuration.userContentController,
                privacySettings: pageConfiguration.privacySettings,
                url: currentURL ?? currentAdBlockURL,
                liteMode: enabled,
                shouldApply: { [weak self] in
                    self?.contentRuleListGeneration == rulesGen
                }
            ) {
                continuation.resume()
            }
        }
    }

    @MainActor
    func waitForNavigationReady(until readiness: BrowserNavigationReadiness = .interactive, timeoutMs: Int) async throws -> URL? {
        if readiness == .load {
            return try await waitForNavigationFinish(timeoutMs: timeoutMs)
        }
        if isDOMReadyForCurrentNav || (!isLoading && currentURL != nil && pendingLoadRequest == nil) {
            return currentURL
        }

        let waiterID = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let finish: (Swift.Result<URL?, Error>) -> Void = { result in
                guard !resumed else { return }
                resumed = true
                self.domReadyWaiters.removeValue(forKey: waiterID)
                continuation.resume(with: result)
            }

            domReadyWaiters[waiterID] = finish

            let delay = DispatchTimeInterval.milliseconds(max(100, timeoutMs))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.domReadyWaiters[waiterID] != nil else { return }
                finish(.success(self.currentURL))
            }
        }
    }

    @MainActor
    func waitForNavigationFinish(timeoutMs: Int) async throws -> URL? {
        if !isLoading, currentURL != nil, pendingLoadRequest == nil {
            return currentURL
        }

        let waiterID = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let finish: (Swift.Result<URL?, Error>) -> Void = { result in
                guard !resumed else { return }
                resumed = true
                self.navigationWaiters.removeValue(forKey: waiterID)
                continuation.resume(with: result)
            }

            navigationWaiters[waiterID] = finish

            let delay = DispatchTimeInterval.milliseconds(max(100, timeoutMs))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.navigationWaiters[waiterID] != nil else { return }
                finish(.success(self.currentURL))
            }
        }
    }

    private func resolveDOMReadyWaiters(with result: Swift.Result<URL?, Error>) {
        guard !domReadyWaiters.isEmpty else { return }
        let waiters = domReadyWaiters.values
        domReadyWaiters.removeAll()
        for waiter in waiters {
            waiter(result)
        }
    }

    private func resolveNavigationWaiters(with result: Swift.Result<URL?, Error>) {
        resolveDOMReadyWaiters(with: result)
        guard !navigationWaiters.isEmpty else { return }
        let waiters = navigationWaiters.values
        navigationWaiters.removeAll()
        for waiter in waiters {
            waiter(result)
        }
    }

    func takeSnapshot(
        configuration: BrowserSnapshotConfiguration,
        completion: @escaping (NSImage?, Error?) -> Void
    ) {
        let snapshotConfiguration = WKSnapshotConfiguration()
        snapshotConfiguration.afterScreenUpdates = configuration.afterScreenUpdates
        if let rect = configuration.rect {
            snapshotConfiguration.rect = rect
        }
        if let width = configuration.snapshotWidth {
            snapshotConfiguration.snapshotWidth = width
        }
        webView.takeSnapshot(with: snapshotConfiguration, completionHandler: completion)
    }

    func closeMediaPresentations(completion: @escaping () -> Void) {
        webView.closeAllMediaPresentations(completionHandler: completion)
    }

    func teardown() {
        resolveNavigationWaiters(with: .failure(CancellationError()))
        pendingLoadRequest = nil
        pendingReload = false
        isDOMReadyForCurrentNav = false
        hasInstalledAgentRuntime = false
        onFindResult = nil
        delegate = nil
        titleObservation?.invalidate()
        loadingObservation?.invalidate()
        canGoBackObservation?.invalidate()
        canGoForwardObservation?.invalidate()
        titleObservation = nil
        loadingObservation = nil
        canGoBackObservation = nil
        canGoForwardObservation = nil
        pinchZoomPreferenceCancellable?.cancel()
        pinchZoomPreferenceCancellable = nil

        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil

        if ownsUserContentController {
            let controller = webView.configuration.userContentController
            controller.removeAllUserScripts()
            controller.removeAllContentRuleLists()
            for messageName in registeredMessageNames {
                controller.removeScriptMessageHandler(forName: messageName)
            }
            registeredMessageNames.removeAll()
            for messageName in registeredAutofillMessageNames {
                controller.removeScriptMessageHandler(forName: messageName, contentWorld: Self.autofillWorld)
            }
            registeredAutofillMessageNames.removeAll()
            if hasRegisteredAgentReadyHandler {
                controller.removeScriptMessageHandler(
                    forName: AgentRuntimeScriptStore.readyMessageName,
                    contentWorld: Self.agentWorld
                )
                hasRegisteredAgentReadyHandler = false
            }
        }

        // Drop page content before release so WebKit can retire the WebContent
        // helper promptly instead of keeping a warm process around after hibernate/quit.
        if webView.url != nil {
            webView.loadHTMLString("", baseURL: nil)
            webView.stopLoading()
        }
        webView.removeFromSuperview()
        Self.unregisterPage(for: webView)
    }

    func bypassSSL(for host: String) {
        sslBypassedHosts.insert(host)
    }

    static func isAttachmentResponse(_ response: URLResponse) -> Bool {
        guard let httpResponse = response as? HTTPURLResponse,
              let disposition = httpResponse.value(forHTTPHeaderField: "Content-Disposition")
        else {
            return false
        }
        let primaryDirective = disposition
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return primaryDirective == "attachment"
    }

    private func flushPendingNavigationIfNeeded() {
        if let pendingLoadRequest {
            self.pendingLoadRequest = nil
            isDOMReadyForCurrentNav = false
            webView.load(pendingLoadRequest)
            return
        }

        if pendingReload {
            pendingReload = false
            isDOMReadyForCurrentNav = false
            webView.reload()
        }
    }

    private func emitNavigationEvent(
        phase: BrowserNavigationPhase,
        url: URL?,
        title: String?,
        progress: Double,
        isLoading: Bool
    ) {
        delegate?.browserPage(
            self,
            didUpdateNavigation: BrowserNavigationEvent(
                phase: phase,
                url: url,
                title: title,
                progress: progress,
                isLoading: isLoading
            )
        )
    }

    private func handleCancelledNavigationError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private func mapInjectionTime(_ injectionTime: BrowserUserScriptInjectionTime) -> WKUserScriptInjectionTime {
        switch injectionTime {
        case .atDocumentStart:
            return .atDocumentStart
        case .atDocumentEnd:
            return .atDocumentEnd
        }
    }

    // MARK: - Script Message Routing

    fileprivate func handleScriptMessage(_ message: WKScriptMessage) {
        if let sourceWebView = message.webView, sourceWebView !== webView {
            if let targetPage = Self.page(for: sourceWebView) {
                targetPage.deliverScriptMessage(message)
            }
            return
        }
        deliverScriptMessage(message)
    }

    private func deliverScriptMessage(_ message: WKScriptMessage) {
        if message.name == AgentRuntimeScriptStore.readyMessageName {
            isDOMReadyForCurrentNav = true
            resolveDOMReadyWaiters(with: .success(currentURL))
            return
        }
        delegate?.browserPage(
            self,
            didReceiveScriptMessage: BrowserScriptMessage(name: message.name, body: message.body)
        )
    }

    fileprivate func handleAutofillScriptMessage(
        _ message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        if let sourceWebView = message.webView, sourceWebView !== webView {
            if let targetPage = Self.page(for: sourceWebView) {
                targetPage.deliverAutofillScriptMessage(message, replyHandler: replyHandler)
            } else {
                replyHandler("{}", nil)
            }
            return
        }
        deliverAutofillScriptMessage(message, replyHandler: replyHandler)
    }

    private func deliverAutofillScriptMessage(
        _ message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard DuckDuckGoAutofillScriptBuilder.verifySecret(in: message.body, expectedSecret: autofillSecret) else {
            replyHandler("{}", nil)
            return
        }
        if message.name == DuckDuckGoAutofillScriptBuilder.runtimeRequestMessageName {
            guard let runtimeSource = buildAutofillRuntimeSource() else {
                replyHandler("{\"loaded\":false}", nil)
                return
            }
            let targetWebView = message.webView ?? webView
            targetWebView.evaluateJavaScript(
                runtimeSource,
                in: message.frameInfo,
                in: Self.autofillWorld
            ) { result in
                switch result {
                case .success:
                    replyHandler("{\"loaded\":true}", nil)
                case .failure:
                    replyHandler("{\"loaded\":false}", nil)
                }
            }
            return
        }
        guard let delegate else {
            replyHandler("{}", nil)
            return
        }
        let frameURL = message.frameInfo.request.url ?? currentURL
        delegate.browserPage(
            self,
            didReceiveAutofillMessage: message.name,
            body: message.body,
            frameURL: frameURL,
            isMainFrame: message.frameInfo.isMainFrame,
            replyHandler: replyHandler
        )
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.shouldPerformDownload {
            isDownloadNavigation = true
            decisionHandler(.download)
            return
        }

        let action = BrowserNavigationAction(
            request: navigationAction.request,
            modifierFlags: navigationAction.modifierFlags
        )

        let policy = delegate?.browserPage(self, decidePolicyFor: action) ?? .allow
        if case .allow = policy,
           ownsUserContentController,
           navigationAction.targetFrame?.isMainFrame != false,
           let targetURL = navigationAction.request.url
        {
            updateAdBlockForNavigation(to: targetURL)
        }

        switch policy {
        case .allow:
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
        case .openInNewTab:
            if let url = navigationAction.request.url {
                delegate?.browserPage(self, didRequestOpenInNewTab: url)
            }
            decisionHandler(.cancel)
        }
    }

    private func updateAdBlockForNavigation(to targetURL: URL) {
        currentAdBlockURL = targetURL
        let privacy = pageConfiguration.privacySettings
        let bypassed = !privacy.adBlock.enabled || privacy.adBlock.isDomainAllowed(for: targetURL)
        let contentController = webView.configuration.userContentController

        if lastAppliedAdBlockBypass != bypassed {
            lastAppliedAdBlockBypass = bypassed
            let rulesGen = nextContentRuleListGeneration()
            if !BrowserPrivacyService.shared.applyCachedContentRuleListsIfReady(
                to: contentController,
                privacySettings: privacy,
                url: targetURL,
                liteMode: isLiteRuleListDesired
            ) {
                BrowserPrivacyService.shared.applyContentRuleLists(
                    to: contentController,
                    privacySettings: privacy,
                    url: targetURL,
                    liteMode: isLiteRuleListDesired,
                    shouldApply: { [weak self] in
                        self?.contentRuleListGeneration == rulesGen
                    }
                ) {}
            }
        }

        rebuildUserScripts(on: contentController, targetURL: targetURL, forceRebuildStatic: false)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        let downloadURL = navigationAction.request.url ?? currentURL ?? URL(string: "about:blank")!
        let task = BrowserDownloadTask(download: download, originalURL: downloadURL)
        delegate?.browserPage(self, didStartDownload: task)
        isDownloadNavigation = false
        originalURL = nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isDOMReadyForCurrentNav = false
        if !isDownloadNavigation {
            originalURL = lastCommittedURL
            emitNavigationEvent(
                phase: .started,
                url: webView.url,
                title: webView.title,
                progress: 10.0,
                isLoading: true
            )
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if !isDownloadNavigation {
            lastCommittedURL = webView.url
            emitNavigationEvent(
                phase: .committed,
                url: webView.url,
                title: webView.title,
                progress: max(webView.estimatedProgress * 100.0, 20.0),
                isLoading: true
            )
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isDOMReadyForCurrentNav = true
        if !isDownloadNavigation {
            lastCommittedURL = webView.url
            emitNavigationEvent(
                phase: .finished,
                url: webView.url,
                title: webView.title,
                progress: 100.0,
                isLoading: false
            )
            originalURL = nil
        }
        resolveNavigationWaiters(with: .success(webView.url))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard !isDownloadNavigation else {
            originalURL = nil
            resolveNavigationWaiters(with: .success(webView.url))
            return
        }

        emitNavigationEvent(
            phase: .finished,
            url: webView.url,
            title: webView.title,
            progress: 100.0,
            isLoading: false
        )

        if handleCancelledNavigationError(error) {
            resolveNavigationWaiters(with: .success(webView.url))
        } else {
            delegate?.browserPage(self, didFailNavigationWith: error, failingURL: webView.url)
            resolveNavigationWaiters(with: .failure(error))
        }
        originalURL = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !isDownloadNavigation else {
            originalURL = nil
            resolveNavigationWaiters(with: .success(webView.url))
            return
        }

        emitNavigationEvent(
            phase: .finished,
            url: webView.url,
            title: webView.title,
            progress: 100.0,
            isLoading: false
        )

        if handleCancelledNavigationError(error) {
            resolveNavigationWaiters(with: .success(webView.url))
            return
        }

        let nsError = error as NSError
        let failingURL = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url
        delegate?.browserPage(self, didFailNavigationWith: error, failingURL: failingURL)
        resolveNavigationWaiters(with: .failure(error))
        originalURL = nil
    }

    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let authMethod = challenge.protectionSpace.authenticationMethod
        if authMethod == NSURLAuthenticationMethodServerTrust,
           let serverTrust = challenge.protectionSpace.serverTrust,
           sslBypassedHosts.contains(challenge.protectionSpace.host)
        {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
            return
        }

        if authMethod == NSURLAuthenticationMethodHTTPBasic
            || authMethod == NSURLAuthenticationMethodHTTPDigest
            || authMethod == NSURLAuthenticationMethodDefault
        {
            guard let delegate else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            let info = BrowserHTTPAuthenticationChallenge(
                host: challenge.protectionSpace.host,
                port: challenge.protectionSpace.port,
                realm: challenge.protectionSpace.realm,
                previousFailureCount: challenge.previousFailureCount
            )
            delegate.browserPage(self, requestHTTPAuthenticationFor: info) { creds in
                if let creds {
                    let credential = URLCredential(
                        user: creds.username,
                        password: creds.password,
                        persistence: .forSession
                    )
                    completionHandler(.useCredential, credential)
                } else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                }
            }
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if navigationResponse.canShowMIMEType, !Self.isAttachmentResponse(navigationResponse.response) {
            isDownloadNavigation = false
            originalURL = nil
            decisionHandler(.allow)
            return
        }

        isDownloadNavigation = true
        emitNavigationEvent(
            phase: .finished,
            url: originalURL,
            title: webView.title,
            progress: 0,
            isLoading: false
        )
        decisionHandler(.download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        guard let downloadURL = navigationResponse.response.url else { return }
        let task = BrowserDownloadTask(download: download, originalURL: downloadURL)
        delegate?.browserPage(self, didStartDownload: task)
        isDownloadNavigation = false
        originalURL = nil
    }

    // MARK: - WKUIDelegate

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        guard let delegate else {
            decisionHandler(.deny)
            return
        }
        let pageURL = URL(string: "\(origin.protocol)://\(origin.host):\(origin.port)")
        delegate.browserPage(self, requestPermission: .mediaCapture, origin: pageURL) { decision in
            decisionHandler(decision == .grant ? .grant : .deny)
        }
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) {
        guard let delegate else {
            completionHandler(nil)
            return
        }
        delegate.browserPage(
            self,
            runOpenPanelWith: BrowserOpenPanelOptions(
                allowsDirectories: parameters.allowsDirectories,
                allowsMultipleSelection: parameters.allowsMultipleSelection
            ),
            completion: completionHandler
        )
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let delegate else { return nil }

        let popupWebView = LinoWKWebView(frame: .zero, configuration: configuration)
        popupWebView.handlesBackForwardSwipeGestures = pageConfiguration.allowsBackForwardNavigationGestures
        popupWebView.customUserAgent = (pageConfiguration.userAgent?.isEmpty == false)
            ? pageConfiguration.userAgent
            : MacDevicePreset.defaultSafariUA
        let popupPage = BrowserPage(
            profile: profile,
            configuration: pageConfiguration,
            delegate: nil,
            existingWebView: popupWebView
        )
        let action = BrowserNavigationAction(
            request: navigationAction.request,
            modifierFlags: navigationAction.modifierFlags
        )
        if delegate.browserPage(self, didCreatePopupPage: popupPage, for: action) {
            return popupWebView
        }

        popupPage.teardown()
        if let url = navigationAction.request.url {
            delegate.browserPage(self, didRequestOpenInNewTab: url)
        }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        delegate?.browserPageDidRequestClose(self)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        delegate?.browserPage(self, runJavaScriptAlert: message)
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let delegate else {
            completionHandler(false)
            return
        }
        delegate.browserPage(self, runJavaScriptConfirm: message, completion: completionHandler)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        guard let delegate else {
            completionHandler(nil)
            return
        }
        delegate.browserPage(
            self,
            runJavaScriptPrompt: prompt,
            defaultText: defaultText,
            completion: completionHandler
        )
    }
}
