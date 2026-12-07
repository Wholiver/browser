import AppKit
import Foundation

enum BrowserNavigationReadiness {
    case interactive
    case load
}

enum AgentRuntimeScriptStore {
    static let readyMessageName = "__vellumAgentReady"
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
                if (typeof window.__vellumNativePost === 'function') {
                    window.__vellumNativePost(JSON.stringify({ name: '\(readyMessageName)', body: location.href || '' }));
                }
            } catch (_) {}
        })();
        """
    }
}

final class BrowserPage: NSObject, VellumCEFBrowserDelegate {
    static let agentWorldName = "vellum.agent"
    weak var delegate: BrowserPageDelegate?

    private let spaceID: UUID
    private let profile: BrowserEngineProfile
    private var pageConfiguration: BrowserPageConfiguration
    private let cefBrowser: VellumCEFBrowser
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
    private var cachedLoading = false
    private var cachedCanGoBack = false
    private var cachedCanGoForward = false
    private var hasReceivedLoadingState = false
    private var cachedTitle: String?
    private var cachedProgress: Double = 0.0
    var onFindResult: ((Int, Int, Bool) -> Void)?

    var isPrivate: Bool {
        profile.isPrivate
    }

    var customUserAgent: String? {
        cefBrowser.customUserAgent
    }

    init(
        profile: BrowserEngineProfile,
        configuration: BrowserPageConfiguration,
        delegate: BrowserPageDelegate?,
        existingCEFBrowser: VellumCEFBrowser? = nil,
        initialURL: URL? = nil
    ) {
        self.spaceID = profile.identifier
        self.profile = profile
        self.pageConfiguration = configuration
        self.delegate = delegate
        self.acceptLanguageHeader = Self.buildAcceptLanguageHeader(from: configuration.environmentSettings)

        let cefScripts = Self.buildCEFUserScripts(
            from: configuration.userScripts,
            includeAgentRuntime: false
        )
        let clientHintsJSON = Self.buildClientHintsJSON(for: configuration.environmentSettings)
        let timezone = configuration.environmentSettings.isIsolationEnabled
            ? configuration.environmentSettings.effectiveTimezone
            : nil
        let cookiePolicy = BrowserEngineProfile.mapCookiePolicy(configuration.privacySettings.cookiesPolicy)
        let canFastStart = existingCEFBrowser == nil && profile.canNavigateImmediately(
            for: configuration.environmentSettings,
            privacySettings: configuration.privacySettings
        )
        let bootURL: URL? = canFastStart ? initialURL : nil

        if let existingCEFBrowser {
            self.cefBrowser = existingCEFBrowser
        } else {
            self.cefBrowser = VellumCEFBrowser(
                context: profile.cefContext,
                userScripts: cefScripts,
                userAgent: configuration.userAgent,
                clientHintsJSON: clientHintsJSON,
                acceptLanguage: self.acceptLanguageHeader,
                timezone: timezone,
                blockTrackers: configuration.privacySettings.blockThirdPartyTrackers,
                cookiePolicy: cookiePolicy,
                inspectableDebugging: configuration.allowsInspectableDebugging,
                initialURL: bootURL
            )
        }

        super.init()
        self.cefBrowser.delegate = self

        if existingCEFBrowser != nil {
            self.isReadyForNavigation = true
            return
        }

        if canFastStart {
            self.isReadyForNavigation = true
            if bootURL != nil {
                self.cachedLoading = true
            }
        }

        profile.applyAcceptLanguages(acceptLanguageHeader)

        let savedProxies = SettingsStore.shared.savedProxies
        var proxyDone = false
        var privacyDone = false
        let markReadyIfAllDone: () -> Void = { [weak self] in
            guard proxyDone, privacyDone, let self else { return }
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

        if !canFastStart, let initialURL {
            pendingLoadRequest = URLRequest(url: initialURL)
        }
    }

    private static func buildAcceptLanguageHeader(from settings: SpaceEnvironmentSettings) -> String? {
        guard let langs = settings.effectiveLanguages, !langs.isEmpty else { return nil }
        return langs.enumerated().map { idx, lang in
            idx == 0 ? lang : "\(lang);q=\(String(format: "%.1f", max(0.1, 1.0 - Double(idx) * 0.1)))"
        }.joined(separator: ", ")
    }

    private static func buildClientHintsJSON(for settings: SpaceEnvironmentSettings) -> String? {
        let metadata = MacDevicePreset.chromiumClientHintsMetadata()
        guard JSONSerialization.isValidJSONObject(metadata),
              let data = try? JSONSerialization.data(withJSONObject: metadata),
              let json = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return json
    }

    private static func buildCEFUserScripts(
        from scripts: [BrowserUserScript],
        includeAgentRuntime: Bool
    ) -> [VellumCEFUserScript] {
        var result = scripts.map { script in
            VellumCEFUserScript(
                name: script.name,
                source: script.source,
                atDocumentStart: script.injectionTime == .atDocumentStart,
                forMainFrameOnly: script.forMainFrameOnly,
                worldName: nil
            )
        }

        if includeAgentRuntime {
            if let runtimeSource = AgentRuntimeScriptStore.runtimeSource() {
                result.append(
                    VellumCEFUserScript(
                        name: "vellum-agent-runtime",
                        source: runtimeSource,
                        atDocumentStart: false,
                        forMainFrameOnly: true,
                        worldName: Self.agentWorldName
                    )
                )
            }
            result.append(
                VellumCEFUserScript(
                    name: "vellum-agent-ready",
                    source: AgentRuntimeScriptStore.domReadyScriptSource(),
                    atDocumentStart: false,
                    forMainFrameOnly: true,
                    worldName: Self.agentWorldName
                )
            )
        }
        return result
    }

    /// Hot-swaps user scripts, UA, emulation, privacy, and proxy settings on a live CEF browser
    /// without destroying/recreating the page.
    func applyUpdatedConfiguration(
        profile: BrowserEngineProfile,
        userScripts: [BrowserUserScript],
        environmentSettings: SpaceEnvironmentSettings,
        userAgent: String?
    ) {
        let privacySettings = SettingsStore.shared.privacySettings(for: profile.identifier)
        let inspectable = SettingsStore.shared.webInspectorEnabled
        acceptLanguageHeader = Self.buildAcceptLanguageHeader(from: environmentSettings)

        let effectiveUA = (userAgent?.isEmpty == false) ? userAgent : pageConfiguration.userAgent
        let timezone = environmentSettings.isIsolationEnabled ? environmentSettings.effectiveTimezone : nil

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

        let cefScripts = Self.buildCEFUserScripts(
            from: userScripts,
            includeAgentRuntime: hasInstalledAgentRuntime
        )
        cefBrowser.updateUserScripts(cefScripts)
        cefBrowser.updateEmulationUserAgent(
            effectiveUA,
            clientHintsJSON: Self.buildClientHintsJSON(for: environmentSettings),
            acceptLanguage: acceptLanguageHeader,
            timezone: timezone
        )
        cefBrowser.updatePrivacyBlockTrackers(
            privacySettings.blockThirdPartyTrackers,
            cookiePolicy: BrowserEngineProfile.mapCookiePolicy(privacySettings.cookiesPolicy)
        )
        cefBrowser.setInspectableDebugging(inspectable)

        profile.applyAcceptLanguages(acceptLanguageHeader)
        profile.applyCookiePolicyIfNeeded(privacySettings.cookiesPolicy) {}
        profile.applyEnvironmentProxyAsync(
            environmentSettings,
            savedProxies: SettingsStore.shared.savedProxies
        ) {}
    }

    var contentView: NSView {
        cefBrowser.contentView
    }

    var window: NSWindow? {
        cefBrowser.contentView.window
    }

    var currentURL: URL? {
        cefBrowser.currentURL
    }

    var title: String? {
        cachedTitle ?? cefBrowser.title
    }

    var canGoBack: Bool {
        hasReceivedLoadingState ? cachedCanGoBack : cefBrowser.canGoBack
    }

    var canGoForward: Bool {
        hasReceivedLoadingState ? cachedCanGoForward : cefBrowser.canGoForward
    }

    var isLoading: Bool {
        hasReceivedLoadingState ? cachedLoading : (cachedLoading || cefBrowser.isLoading)
    }

    var estimatedProgress: Double {
        cachedProgress
    }

    var pageZoom: CGFloat {
        cefBrowser.pageZoom
    }

    func setPageZoom(_ zoom: CGFloat) {
        cefBrowser.setPageZoom(zoom)
    }

    func setHidden(_ hidden: Bool) {
        cefBrowser.setHidden(hidden)
    }

    func openDevTools() {
        cefBrowser.openDevTools()
    }

    func find(text: String, forward: Bool = true, matchCase: Bool = false, findNext: Bool = false) {
        cefBrowser.findText(text, forward: forward, matchCase: matchCase, findNext: findNext)
    }

    func stopFinding(clearSelection: Bool = true) {
        cefBrowser.stopFindingAndClearSelection(clearSelection)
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

        if let url = effectiveRequest.url {
            isDOMReadyForCurrentNav = false
            cachedLoading = true
            cefBrowser.load(url, extraHeaders: effectiveRequest.allHTTPHeaderFields)
        }
    }

    func reload() {
        isDOMReadyForCurrentNav = false
        cachedLoading = true
        guard isReadyForNavigation else {
            if pendingLoadRequest == nil {
                pendingReload = true
            }
            return
        }

        cefBrowser.reload()
    }

    func goBack() {
        isDOMReadyForCurrentNav = false
        cachedLoading = true
        cefBrowser.goBack()
    }

    func goForward() {
        isDOMReadyForCurrentNav = false
        cachedLoading = true
        cefBrowser.goForward()
    }

    func stopLoading() {
        cefBrowser.stopLoading()
    }

    func evaluateJavaScript(_ script: String, completion: ((Any?, Error?) -> Void)? = nil) {
        cefBrowser.evaluateJavaScript(script, inWorld: nil, completion: completion)
    }

    @MainActor
    func ensureOffscreenViewportIfNeeded(size: CGSize = CGSize(width: 1280, height: 800)) {
        if cefBrowser.contentView.window == nil {
            cefBrowser.setOffscreenViewportSize(size)
        }
    }

    @MainActor
    func callAgentJavaScript(_ functionBody: String, arguments: [String: Any] = [:]) async throws -> Any? {
        let argsJSON = Self.encodeArgumentsJSON(arguments)
        return try await withCheckedThrowingContinuation { continuation in
            cefBrowser.callAsyncJavaScript(
                functionBody,
                argumentsJSON: argsJSON,
                inWorld: Self.agentWorldName
            ) { result, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: result)
                }
            }
        }
    }

    @MainActor
    func callPageJavaScript(_ functionBody: String, arguments: [String: Any] = [:]) async throws -> Any? {
        let argsJSON = Self.encodeArgumentsJSON(arguments)
        return try await withCheckedThrowingContinuation { continuation in
            cefBrowser.callAsyncJavaScript(
                functionBody,
                argumentsJSON: argsJSON,
                inWorld: nil
            ) { result, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: result)
                }
            }
        }
    }

    private static func encodeArgumentsJSON(_ arguments: [String: Any]) -> String? {
        guard !arguments.isEmpty,
              JSONSerialization.isValidJSONObject(arguments),
              let data = try? JSONSerialization.data(withJSONObject: arguments),
              let json = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return json
    }

    func enableInitialLiteMode() {
        isLiteRuleListDesired = true
        cefBrowser.setLiteResourceBlocking(true)
    }

    func ensureAgentRuntimeInstalled() {
        guard !hasInstalledAgentRuntime else { return }
        hasInstalledAgentRuntime = true
        let cefScripts = Self.buildCEFUserScripts(
            from: pageConfiguration.userScripts,
            includeAgentRuntime: true
        )
        cefBrowser.updateUserScripts(cefScripts)
        if let source = AgentRuntimeScriptStore.runtimeSource() {
            cefBrowser.evaluateJavaScript(source, inWorld: Self.agentWorldName, completion: nil)
        }
    }

    @MainActor
    func setLiteResourceBlocking(_ enabled: Bool) async {
        isLiteRuleListDesired = enabled
        cefBrowser.setLiteResourceBlocking(enabled)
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
        let rect = configuration.rect ?? .zero
        let hasClip = configuration.rect != nil
        var scale: CGFloat = 1.0
        if let width = configuration.snapshotWidth?.doubleValue, width > 0 {
            let sourceWidth = hasClip ? rect.width : max(contentView.bounds.width, 1.0)
            scale = min(2.0, max(0.1, CGFloat(width) / sourceWidth))
        }
        cefBrowser.captureScreenshot(
            with: rect,
            hasClip: hasClip,
            scale: scale,
            completion: completion
        )
    }

    func closeMediaPresentations(completion: @escaping () -> Void) {
        let js = """
        (function() {
            try {
                if (document.pictureInPictureElement) {
                    document.exitPictureInPicture().catch(function() {});
                }
                document.querySelectorAll('video, audio').forEach(function(el) {
                    try { el.pause(); } catch (_) {}
                });
            } catch (_) {}
        })();
        """
        cefBrowser.evaluateJavaScript(js, inWorld: nil) { _, _ in
            completion()
        }
    }

    func teardown() {
        resolveNavigationWaiters(with: .failure(CancellationError()))
        pendingLoadRequest = nil
        pendingReload = false
        isDOMReadyForCurrentNav = false
        hasInstalledAgentRuntime = false
        onFindResult = nil
        delegate = nil
        cefBrowser.teardown()
    }

    func bypassSSL(for host: String) {
        sslBypassedHosts.insert(host)
        cefBrowser.bypassSSL(forHost: host)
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
            if let url = pendingLoadRequest.url {
                isDOMReadyForCurrentNav = false
                cachedLoading = true
                cefBrowser.load(url, extraHeaders: pendingLoadRequest.allHTTPHeaderFields)
            }
            return
        }

        if pendingReload {
            pendingReload = false
            cefBrowser.reload()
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

    // MARK: - VellumCEFBrowserDelegate

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        decidePolicyForURLString urlString: String,
        modifierFlags: NSEvent.ModifierFlags
    ) -> VellumCEFNavigationDisposition {
        guard let url = URL(string: urlString) else { return .allow }
        let action = BrowserNavigationAction(request: URLRequest(url: url), modifierFlags: modifierFlags)
        switch delegate?.browserPage(self, decidePolicyFor: action) ?? .allow {
        case .allow:
            return .allow
        case .cancel:
            return .cancel
        case .openInNewTab:
            return .openInNewTab
        }
    }

    func cefBrowser(_ browser: VellumCEFBrowser, didRequestOpenInNewTab url: URL) {
        delegate?.browserPage(self, didRequestOpenInNewTab: url)
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        didCreatePopupBrowser popupBrowser: VellumCEFBrowser,
        for url: URL?
    ) -> Bool {
        guard let delegate else { return false }
        let popupPage = BrowserPage(
            profile: profile,
            configuration: pageConfiguration,
            delegate: nil,
            existingCEFBrowser: popupBrowser
        )
        let reqURL = url ?? URL(string: "about:blank")!
        let action = BrowserNavigationAction(request: URLRequest(url: reqURL), modifierFlags: [])
        if delegate.browserPage(self, didCreatePopupPage: popupPage, for: action) {
            return true
        }
        popupPage.teardown()
        return false
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        didUpdateLoadingState isLoading: Bool,
        canGoBack: Bool,
        canGoForward: Bool
    ) {
        hasReceivedLoadingState = true
        cachedLoading = isLoading
        cachedCanGoBack = canGoBack
        cachedCanGoForward = canGoForward
        emitNavigationEvent(
            phase: .committed,
            url: currentURL,
            title: title,
            progress: cachedProgress * 100.0,
            isLoading: isLoading
        )
    }

    func cefBrowser(_ browser: VellumCEFBrowser, didStartLoad url: URL?) {
        isDOMReadyForCurrentNav = false
        isDownloadNavigation = false
        cachedTitle = nil
        originalURL = lastCommittedURL
        cachedLoading = true
        cachedProgress = 0.1
        emitNavigationEvent(
            phase: .started,
            url: url ?? currentURL,
            title: nil,
            progress: 10.0,
            isLoading: true
        )
    }

    func cefBrowser(_ browser: VellumCEFBrowser, didCommit url: URL?) {
        if let url {
            if lastCommittedURL?.host != url.host {
                cachedTitle = nil
            }
            lastCommittedURL = url
        }
        emitNavigationEvent(
            phase: .committed,
            url: url ?? currentURL,
            title: title,
            progress: max(cachedProgress * 100.0, 20.0),
            isLoading: cachedLoading
        )
    }

    func cefBrowser(_ browser: VellumCEFBrowser, didFinishLoad url: URL?, statusCode: Int) {
        isDOMReadyForCurrentNav = true
        cachedLoading = false
        cachedProgress = 1.0
        if let url {
            lastCommittedURL = url
        }
        emitNavigationEvent(
            phase: .finished,
            url: url ?? currentURL,
            title: title,
            progress: 100.0,
            isLoading: false
        )
        originalURL = nil
        resolveNavigationWaiters(with: .success(url ?? currentURL))
    }

    func cefBrowser(_ browser: VellumCEFBrowser, didFailLoadWithError error: Error, failing failingURL: URL?) {
        cachedLoading = false
        cachedProgress = 1.0

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            emitNavigationEvent(
                phase: .committed,
                url: currentURL,
                title: title,
                progress: 100.0,
                isLoading: false
            )
            resolveNavigationWaiters(with: .success(currentURL))
            return
        }

        delegate?.browserPage(self, didFailNavigationWith: error, failingURL: failingURL ?? currentURL)
        resolveNavigationWaiters(with: .failure(error))
        originalURL = nil
    }

    func cefBrowser(_ browser: VellumCEFBrowser, didUpdateTitle newTitle: String) {
        cachedTitle = newTitle
        emitNavigationEvent(
            phase: .titleUpdated,
            url: currentURL,
            title: newTitle,
            progress: cachedProgress * 100.0,
            isLoading: cachedLoading
        )
    }

    func cefBrowser(_ browser: VellumCEFBrowser, didUpdateProgress progress: Double) {
        cachedProgress = progress
    }

    func cefBrowser(_ browser: VellumCEFBrowser, didReceiveDOMReadyFor url: URL?) {
        isDOMReadyForCurrentNav = true
        resolveDOMReadyWaiters(with: .success(url ?? currentURL))
    }

    func cefBrowser(_ browser: VellumCEFBrowser, didReceiveScriptMessageName name: String, body: Any?) {
        cefBrowser(browser, didReceiveScriptMessageName: name, body: body, frameID: nil, frameURL: nil)
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        didReceiveScriptMessageName name: String,
        body: Any?,
        frameID: String?
    ) {
        cefBrowser(browser, didReceiveScriptMessageName: name, body: body, frameID: frameID, frameURL: nil)
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        didReceiveScriptMessageName name: String,
        body: Any?,
        frameID: String?,
        frameURL: URL?
    ) {
        if name == AgentRuntimeScriptStore.readyMessageName {
            isDOMReadyForCurrentNav = true
            resolveDOMReadyWaiters(with: .success(currentURL))
            return
        }
        if name == "passkey" {
            handlePasskeyBridgeMessage(body, frameID: frameID, frameURL: frameURL)
            return
        }
        delegate?.browserPage(self, didReceiveScriptMessage: BrowserScriptMessage(name: name, body: body))
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        didUpdateFindResultCount count: Int,
        activeMatchOrdinal: Int,
        finalUpdate: Bool
    ) {
        onFindResult?(count, activeMatchOrdinal, finalUpdate)
    }

    private func handlePasskeyBridgeMessage(_ body: Any?, frameID: String?, frameURL: URL?) {
        guard let payload = body as? [String: Any],
              let requestID = payload["requestId"] as? String
        else {
            return
        }

        let originURL = frameURL ?? currentURL
        let spaceID = self.spaceID
        Task { @MainActor [weak self] in
            let response = await VellumPasskeyAuthenticator.shared.handleBridgeRequest(
                payload,
                pageURL: originURL,
                spaceID: spaceID
            )
            guard let self,
                  JSONSerialization.isValidJSONObject(response),
                  let respData = try? JSONSerialization.data(withJSONObject: response),
                  let respJSON = String(data: respData, encoding: .utf8),
                  let idData = try? JSONSerialization.data(withJSONObject: [requestID]),
                  let idArrayJSON = String(data: idData, encoding: .utf8),
                  idArrayJSON.count >= 2
            else {
                return
            }
            let safeIDLiteral = String(idArrayJSON.dropFirst().dropLast())
            let js = "window.__vellumPasskeyResolve && window.__vellumPasskeyResolve(\(safeIDLiteral), \(respJSON));"
            self.cefBrowser.evaluateJavaScript(js, inFrameID: frameID)
        }
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        requestMediaPermissionForOrigin origin: URL?,
        completion: @escaping (Bool) -> Void
    ) {
        guard let delegate else {
            completion(false)
            return
        }
        delegate.browserPage(self, requestPermission: .mediaCapture, origin: origin) { decision in
            completion(decision == .grant)
        }
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        runOpenPanelAllowsDirectories allowsDirectories: Bool,
        allowsMultipleSelection: Bool,
        completion: @escaping ([URL]?) -> Void
    ) {
        guard let delegate else {
            completion(nil)
            return
        }
        delegate.browserPage(
            self,
            runOpenPanelWith: BrowserOpenPanelOptions(
                allowsDirectories: allowsDirectories,
                allowsMultipleSelection: allowsMultipleSelection
            ),
            completion: completion
        )
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        runJavaScriptAlert message: String,
        completion: @escaping () -> Void
    ) {
        delegate?.browserPage(self, runJavaScriptAlert: message)
        completion()
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        runJavaScriptConfirm message: String,
        completion: @escaping (Bool) -> Void
    ) {
        guard let delegate else {
            completion(false)
            return
        }
        delegate.browserPage(self, runJavaScriptConfirm: message, completion: completion)
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        runJavaScriptPrompt prompt: String,
        defaultText: String?,
        completion: @escaping (String?) -> Void
    ) {
        guard let delegate else {
            completion(nil)
            return
        }
        delegate.browserPage(self, runJavaScriptPrompt: prompt, defaultText: defaultText, completion: completion)
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        requestHTTPAuthForHost host: String,
        port: Int,
        realm: String?,
        previousFailureCount: Int,
        completion: @escaping (String?, String?) -> Void
    ) {
        guard let delegate else {
            completion(nil, nil)
            return
        }
        let info = BrowserHTTPAuthenticationChallenge(
            host: host,
            port: port,
            realm: realm,
            previousFailureCount: previousFailureCount
        )
        delegate.browserPage(self, requestHTTPAuthenticationFor: info) { creds in
            completion(creds?.username, creds?.password)
        }
    }

    func cefBrowser(_ browser: VellumCEFBrowser, didStartDownload download: VellumCEFDownloadHandle) {
        cefBrowser(browser, didStartDownload: download, isDownloadNavigation: false)
    }

    func cefBrowser(
        _ browser: VellumCEFBrowser,
        didStartDownload download: VellumCEFDownloadHandle,
        isDownloadNavigation: Bool
    ) {
        self.isDownloadNavigation = isDownloadNavigation
        let task = BrowserDownloadTask(handle: download)
        delegate?.browserPage(self, didStartDownload: task)
    }

    func cefBrowserDidRequestClose(_ browser: VellumCEFBrowser) {
        delegate?.browserPageDidRequestClose(self)
    }

    func cefBrowserDidRequestActivate(_ browser: VellumCEFBrowser) {
        delegate?.browserPageDidRequestActivate(self)
    }
}
