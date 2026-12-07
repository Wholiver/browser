import Foundation

final class BrowserEngineProfile {
    private enum AppliedProxyState: Equatable {
        case unset
        case system
        case direct
        case socks5(Int)
        case failClosed
    }

    let identifier: UUID
    let isPrivate: Bool
    let cefContext: VellumCEFContext
    private var lastAppliedCookiePolicy: CookiesPolicy?
    private let cookiePolicyLock = NSLock()
    private var lastAppliedProxyState: AppliedProxyState = .unset
    private let proxyLock = NSLock()
    private var lastAppliedAcceptLanguages: String?
    private var hasAppliedAcceptLanguages = false
    private let acceptLangLock = NSLock()
    private var singBoxRestartObserver: NSObjectProtocol?

    init(identifier: UUID, isPrivate: Bool) {
        self.identifier = identifier
        self.isPrivate = isPrivate
        self.cefContext = VellumCEFContext(identifier: identifier.uuidString, isPrivate: isPrivate)
        self.singBoxRestartObserver = NotificationCenter.default.addObserver(
            forName: .singBoxDidRestart,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let spaceId = note.userInfo?["spaceId"] as? UUID,
                  spaceId == self.identifier
            else { return }
            if let port = note.userInfo?["port"] as? Int {
                self.applyResolvedProxyState(.socks5(port), forceApply: true)
            } else {
                self.applyResolvedProxyState(.failClosed, forceApply: true)
            }
        }
    }

    deinit {
        if let observer = singBoxRestartObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    static func mapCookiePolicy(_ policy: CookiesPolicy) -> VellumCEFCookiePolicy {
        switch policy {
        case .allowAll:
            return .allowAll
        case .blockThirdParty:
            return .blockThirdParty
        case .blockAll:
            return .blockAll
        }
    }

    func applyCookiePolicyIfNeeded(
        _ policy: CookiesPolicy,
        completion: @escaping () -> Void
    ) {
        cookiePolicyLock.lock()
        if lastAppliedCookiePolicy == policy {
            cookiePolicyLock.unlock()
            completion()
            return
        }
        lastAppliedCookiePolicy = policy
        cookiePolicyLock.unlock()

        cefContext.applyCookiePolicy(Self.mapCookiePolicy(policy), completion: completion)
    }

    func applyAcceptLanguages(_ acceptLanguages: String?) {
        acceptLangLock.lock()
        if hasAppliedAcceptLanguages, lastAppliedAcceptLanguages == acceptLanguages {
            acceptLangLock.unlock()
            return
        }
        hasAppliedAcceptLanguages = true
        lastAppliedAcceptLanguages = acceptLanguages
        acceptLangLock.unlock()
        cefContext.applyAcceptLanguages(acceptLanguages)
    }

    func canNavigateImmediately(
        for environmentSettings: SpaceEnvironmentSettings,
        privacySettings: SpacePrivacySettings
    ) -> Bool {
        if environmentSettings.isIsolationEnabled, environmentSettings.proxyBinding.requiresSingBox {
            guard SingBoxManager.shared.runningPortIfMatching(
                for: identifier,
                binding: environmentSettings.proxyBinding,
                savedProxies: SettingsStore.shared.savedProxies
            ) != nil else {
                return false
            }
        }
        proxyLock.lock()
        let proxyApplied = lastAppliedProxyState != .unset
        proxyLock.unlock()
        cookiePolicyLock.lock()
        let cookieApplied = lastAppliedCookiePolicy == privacySettings.cookiesPolicy
        cookiePolicyLock.unlock()
        return proxyApplied && cookieApplied
    }

    private func updateProxyStateIfNeeded(_ newState: AppliedProxyState) -> Bool {
        proxyLock.lock()
        defer { proxyLock.unlock() }
        if lastAppliedProxyState == newState {
            return false
        }
        // Always apply even on .unset -> .direct because CEF persists the "proxy"
        // preference in ChromiumProfiles/<space-uuid>/Preferences across restarts.
        lastAppliedProxyState = newState
        return true
    }

    private func applyResolvedProxyState(
        _ state: AppliedProxyState,
        forceApply: Bool = false,
        completion: (() -> Void)? = nil
    ) {
        let changed = updateProxyStateIfNeeded(state)
        guard changed || forceApply else {
            completion?()
            return
        }

        switch state {
        case .unset, .system:
            cefContext.applyProxyMode(.system, socks5Port: 0, completion: completion)
        case .direct:
            cefContext.applyProxyMode(.direct, socks5Port: 0, completion: completion)
        case .socks5(let port):
            cefContext.applyProxyMode(.socks5, socks5Port: port, completion: completion)
        case .failClosed:
            cefContext.applyProxyMode(.failClosed, socks5Port: 1, completion: completion)
        }
    }

    func applyEnvironmentProxy(
        _ settings: SpaceEnvironmentSettings,
        savedProxies: [SavedProxyProfile]
    ) {
        guard settings.isIsolationEnabled else {
            SingBoxManager.shared.stopInstance(for: identifier)
            applyResolvedProxyState(.system)
            return
        }

        let binding = settings.proxyBinding
        if !binding.requiresSingBox {
            SingBoxManager.shared.stopInstance(for: identifier)
            if case .direct = binding {
                applyResolvedProxyState(.direct)
            } else {
                applyResolvedProxyState(.system)
            }
            return
        }

        if let port = SingBoxManager.shared.ensureProxyPort(
            for: identifier,
            binding: binding,
            savedProxies: savedProxies
        ) {
            applyResolvedProxyState(.socks5(port))
        } else {
            applyResolvedProxyState(.failClosed)
        }
    }

    /// Non-blocking proxy application: returns synchronously on fast paths (system/direct or already-running sing-box),
    /// and starts sing-box on a background queue without blocking the main thread.
    func applyEnvironmentProxyAsync(
        _ settings: SpaceEnvironmentSettings,
        savedProxies: [SavedProxyProfile],
        completion: @escaping () -> Void
    ) {
        guard settings.isIsolationEnabled else {
            SingBoxManager.shared.stopInstance(for: identifier)
            applyResolvedProxyState(.system, completion: completion)
            return
        }

        let binding = settings.proxyBinding
        if !binding.requiresSingBox {
            SingBoxManager.shared.stopInstance(for: identifier)
            if case .direct = binding {
                applyResolvedProxyState(.direct, completion: completion)
            } else {
                applyResolvedProxyState(.system, completion: completion)
            }
            return
        }

        if let existingPort = SingBoxManager.shared.runningPortIfMatching(
            for: identifier,
            binding: binding,
            savedProxies: savedProxies
        ) {
            applyResolvedProxyState(.socks5(existingPort), completion: completion)
            return
        }

        SingBoxManager.shared.ensureProxyPortAsync(
            for: identifier,
            binding: binding,
            savedProxies: savedProxies
        ) { [weak self] port in
            DispatchQueue.main.async {
                guard let self else {
                    completion()
                    return
                }
                if let port {
                    self.applyResolvedProxyState(.socks5(port), completion: completion)
                } else {
                    self.applyResolvedProxyState(.failClosed, completion: completion)
                }
            }
        }
    }

    func clearData(
        ofTypes types: Set<BrowserWebsiteDataType>,
        forHost host: String? = nil,
        completion: (() -> Void)? = nil
    ) {
        var options: VellumCEFClearDataOptions = []
        if types.contains(.all) {
            options = .all
        } else {
            if types.contains(.cookies) {
                options.insert(.cookies)
            }
            if types.contains(.cache) {
                options.insert(.cache)
            }
        }
        guard !options.isEmpty else {
            completion?()
            return
        }
        cefContext.clearDataTypes(options, forHost: host, completion: completion)
    }
}
