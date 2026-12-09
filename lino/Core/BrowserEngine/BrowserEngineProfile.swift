import Foundation
import Network
@preconcurrency import WebKit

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
    let dataStore: WKWebsiteDataStore
    private var lastAppliedCookiePolicy: CookiesPolicy?
    private let cookiePolicyLock = NSLock()
    private var lastAppliedProxyState: AppliedProxyState = .unset
    private let proxyLock = NSLock()
    private var lastAppliedAcceptLanguages: String?
    private let acceptLangLock = NSLock()
    private var singBoxRestartObserver: NSObjectProtocol?

    init(identifier: UUID, isPrivate: Bool) {
        self.identifier = identifier
        self.isPrivate = isPrivate
        if isPrivate {
            self.dataStore = WKWebsiteDataStore.nonPersistent()
        } else {
            self.dataStore = WKWebsiteDataStore(forIdentifier: identifier)
        }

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

        let wkPolicy: WKHTTPCookieStore.CookiePolicy = (policy == .blockAll) ? .disallow : .allow
        let apply = { [dataStore] in
            dataStore.httpCookieStore.setCookiePolicy(wkPolicy, completionHandler: completion)
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func applyAcceptLanguages(_ acceptLanguages: String?) {
        acceptLangLock.lock()
        lastAppliedAcceptLanguages = acceptLanguages
        acceptLangLock.unlock()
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

        let configurations: [ProxyConfiguration]
        switch state {
        case .unset, .system, .direct:
            configurations = []
        case .socks5(let port):
            if let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) {
                let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
                configurations = [ProxyConfiguration(socksv5Proxy: endpoint)]
            } else {
                let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: 1)!)
                configurations = [ProxyConfiguration(socksv5Proxy: endpoint)]
            }
        case .failClosed:
            let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: 1)!)
            configurations = [ProxyConfiguration(socksv5Proxy: endpoint)]
        }

        let apply = { [dataStore] in
            dataStore.proxyConfigurations = configurations
            completion?()
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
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

        let finishWithTimezoneCheck: () -> Void = { [identifier] in
            if settings.isIsolationEnabled,
               case .followProxy = settings.timezoneMode,
               settings.resolvedProxyTimezone == nil
            {
                Task { @MainActor in
                    SettingsStore.shared.resolveProxyTimezoneIfNeeded(for: identifier)
                }
            }
            completion()
        }

        if let existingPort = SingBoxManager.shared.runningPortIfMatching(
            for: identifier,
            binding: binding,
            savedProxies: savedProxies
        ) {
            applyResolvedProxyState(.socks5(existingPort), completion: finishWithTimezoneCheck)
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
                    self.applyResolvedProxyState(.socks5(port), completion: finishWithTimezoneCheck)
                } else {
                    self.applyResolvedProxyState(.failClosed, completion: finishWithTimezoneCheck)
                }
            }
        }
    }

    func clearData(
        ofTypes types: Set<BrowserWebsiteDataType>,
        forHost host: String? = nil,
        completion: (() -> Void)? = nil
    ) {
        let mappedTypes = mapWebsiteDataTypes(types)
        guard !mappedTypes.isEmpty else {
            completion?()
            return
        }

        let execute = { [dataStore] in
            guard let host, !host.isEmpty else {
                dataStore.removeData(ofTypes: mappedTypes, modifiedSince: .distantPast) {
                    completion?()
                }
                return
            }

            dataStore.fetchDataRecords(ofTypes: mappedTypes) { records in
                let targetRecords = records.filter { $0.displayName.localizedCaseInsensitiveContains(host) }
                guard !targetRecords.isEmpty else {
                    completion?()
                    return
                }

                dataStore.removeData(ofTypes: mappedTypes, for: targetRecords) {
                    completion?()
                }
            }
        }

        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }

    private func mapWebsiteDataTypes(_ types: Set<BrowserWebsiteDataType>) -> Set<String> {
        if types.contains(.all) {
            return WKWebsiteDataStore.allWebsiteDataTypes()
        }

        var mapped: Set<String> = []
        if types.contains(.cookies) {
            mapped.insert(WKWebsiteDataTypeCookies)
        }
        if types.contains(.cache) {
            mapped.formUnion([
                WKWebsiteDataTypeDiskCache,
                WKWebsiteDataTypeMemoryCache,
                WKWebsiteDataTypeFetchCache
            ])
        }
        return mapped
    }
}
