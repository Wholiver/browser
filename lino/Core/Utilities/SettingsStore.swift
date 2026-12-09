import AppKit
import Foundation
import SwiftUI

extension Notification.Name {
    static let webInspectorSettingChanged = Notification.Name("WebInspectorSettingChanged")
}

struct SitePermissionSettings: Codable, Hashable, Identifiable {
    var id: String {
        host
    }

    let host: String
    var camera: Bool
    var microphone: Bool
    var location: Bool
    var notifications: Bool
}

enum AutoClearTabsAfter: String, CaseIterable, Identifiable, Codable {
    case never = "Never"
    case oneHour = "1 Hour"
    case oneDay = "1 Day"
    case oneWeek = "1 Week"
    var id: String {
        rawValue
    }

    var displayName: String {
        L10n.string(rawValue)
    }

    var seconds: TimeInterval? {
        switch self {
        case .never: return nil
        case .oneHour: return 3600
        case .oneDay: return 86400
        case .oneWeek: return 604_800
        }
    }
}

struct CustomSearchEngine: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let searchURL: String
    let aliases: [String]
    let faviconData: Data?
    let faviconBackgroundColorData: Data?
    let isAIChat: Bool

    init(
        id: String = UUID().uuidString,
        name: String,
        searchURL: String,
        aliases: [String] = [],
        faviconData: Data? = nil,
        faviconBackgroundColorData: Data? = nil,
        isAIChat: Bool = false
    ) {
        self.id = id
        self.name = name
        self.searchURL = searchURL
        self.aliases = aliases
        self.faviconData = faviconData
        self.faviconBackgroundColorData = faviconBackgroundColorData
        self.isAIChat = isAIChat
    }

    var favicon: NSImage? {
        guard let data = faviconData else { return nil }
        return NSImage(data: data)
    }

    var faviconBackgroundColor: Color? {
        guard let data = faviconBackgroundColorData else { return nil }
        do {
            let nsColor = try NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
            return nsColor.map(Color.init)
        } catch {
            return nil
        }
    }

    static func createWithFavicon(
        id: String = UUID().uuidString,
        name: String,
        searchURL: String,
        aliases: [String] = [],
        isAIChat: Bool = false,
        completion: @escaping (CustomSearchEngine) -> Void
    ) {
        let faviconService = FaviconService.shared

        // Try to fetch favicon synchronously first (from cache)
        if let favicon = faviconService.getFavicon(for: searchURL) {
            let faviconData = favicon.tiffRepresentation
            let backgroundColor = Color(favicon.averageColor())
            let colorData = try? NSKeyedArchiver.archivedData(
                withRootObject: NSColor(backgroundColor),
                requiringSecureCoding: false
            )

            let engine = CustomSearchEngine(
                id: id,
                name: name,
                searchURL: searchURL,
                aliases: aliases,
                faviconData: faviconData,
                faviconBackgroundColorData: colorData,
                isAIChat: isAIChat
            )
            completion(engine)
        } else {
            // Fetch async and update
            faviconService.fetchFaviconSync(for: searchURL) { favicon in
                DispatchQueue.main.async {
                    var faviconData: Data?
                    var colorData: Data?

                    if let favicon {
                        faviconData = favicon.tiffRepresentation
                        let backgroundColor = Color(favicon.averageColor())
                        colorData = try? NSKeyedArchiver.archivedData(
                            withRootObject: NSColor(backgroundColor),
                            requiringSecureCoding: false
                        )
                    }

                    let engine = CustomSearchEngine(
                        id: id,
                        name: name,
                        searchURL: searchURL,
                        aliases: aliases,
                        faviconData: faviconData,
                        faviconBackgroundColorData: colorData,
                        isAIChat: isAIChat
                    )
                    completion(engine)
                }
            }
        }
    }
}

enum AgentDefaultSpaceMode: Equatable, Hashable, Sendable {
    case ask
    case active
    case specific(UUID)

    init(rawStorageValue: String?) {
        guard let raw = rawStorageValue?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            self = .ask
            return
        }
        if raw == "ask" {
            self = .ask
        } else if raw == "active" {
            self = .active
        } else if raw.hasPrefix("space:"),
                  let uuid = UUID(uuidString: String(raw.dropFirst("space:".count)))
        {
            self = .specific(uuid)
        } else if let uuid = UUID(uuidString: raw) {
            self = .specific(uuid)
        } else {
            self = .ask
        }
    }

    var rawStorageValue: String {
        switch self {
        case .ask: return "ask"
        case .active: return "active"
        case .specific(let id): return "space:\(id.uuidString)"
        }
    }
}

class SettingsStore: ObservableObject {
    static let shared = SettingsStore()
    private let defaults = UserDefaults.standard

    // MARK: - Global keys

    private let autoUpdateKey = "settings.autoUpdateEnabled"
    private let trackingThirdPartyKey = "settings.tracking.blockThirdParty"
    private let fingerprintingKey = "settings.tracking.blockFingerprinting"
    private let adBlockingKey = "settings.tracking.adBlocking"
    private let cookiesPolicyKey = "settings.cookies.policy"
    private let sitePermissionsKey = "settings.permissions.sitePermissions"
    private let customSearchEnginesKey = "settings.customSearchEngines"
    private let globalDefaultSearchEngineKey = "settings.globalDefaultSearchEngine"
    private let customKeyboardShortcutsKey = "settings.customKeyboardShortcuts"
    private let tabAliveTimeoutKey = "settings.tabAliveTimeout"
    private let tabRemovalTimeoutKey = "settings.tabRemovalTimeout"
    private let maxRecentTabsKey = "settings.maxRecentTabs"
    private let autoPiPEnabledKey = "settings.autoPiPEnabled"
    private let passwordsEnabledKey = "settings.passwords.enabled"
    private let passwordManagerProviderKey = "settings.passwords.provider"
    private let passwordAutofillEnabledKey = "settings.passwords.autofillEnabled"
    private let passwordAutofillSubmitEnabledKey = "settings.passwords.autofillSubmitEnabled"
    private let passwordSavePromptsEnabledKey = "settings.passwords.savePromptsEnabled"
    private let suppressedPasswordSavePromptHostsKey = "settings.passwords.suppressedSavePromptHosts"
    private let pinchToZoomPageEnabledKey = "settings.zoom.pinchToZoomPageEnabled"
    private let siteZoomLevelsKey = "settings.zoom.siteZoomLevels"
    private let proxySubscriptionsKey = "settings.proxy.subscriptions"
    private let savedProxiesKey = "settings.proxy.savedProxies"
    private let agentInterfaceEnabledKey = "settings.agent.enabled"
    private let agentEdgeGlowEnabledKey = "settings.agent.edgeGlowEnabled"
    private let agentDefaultSpaceModeKey = "settings.agent.defaultSpaceMode"
    private let legacyDefaultAgentSpaceIDKey = "settings.agent.defaultSpaceID"
    private let webInspectorEnabledKey = "settings.developer.webInspectorEnabled"
    private let hasCompletedOnboardingKey = "settings.onboarding.completed"

    // MARK: - Per-Container

    private func keyForDefaultSearch(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).defaultSearch"
    }

    private func keyForDefaultAI(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).defaultAI"
    }

    private func keyForAutoClear(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).autoClearTabsAfter"
    }

    private func keyForPrivacySettings(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).privacy"
    }

    private func keyForEnvironmentSettings(for containerId: UUID) -> String {
        "settings.container.\(containerId.uuidString).environment"
    }

    private let cacheLock = NSLock()
    private var privacySettingsCache: [UUID: SpacePrivacySettings] = [:]
    private var environmentSettingsCache: [UUID: SpaceEnvironmentSettings] = [:]
    private(set) var customSearchEnginesRevision: Int = 0

    @Published var autoUpdateEnabled: Bool {
        didSet { defaults.set(autoUpdateEnabled, forKey: autoUpdateKey) }
    }

    @Published var blockThirdPartyTrackers: Bool {
        didSet {
            defaults.set(blockThirdPartyTrackers, forKey: trackingThirdPartyKey)
            invalidatePrivacyCache()
        }
    }

    @Published var blockFingerprinting: Bool {
        didSet {
            defaults.set(blockFingerprinting, forKey: fingerprintingKey)
            invalidatePrivacyCache()
        }
    }

    @Published var adBlocking: Bool {
        didSet {
            defaults.set(adBlocking, forKey: adBlockingKey)
            invalidatePrivacyCache()
        }
    }

    @Published var cookiesPolicy: CookiesPolicy {
        didSet {
            defaults.set(cookiesPolicy.rawValue, forKey: cookiesPolicyKey)
            invalidatePrivacyCache()
        }
    }

    @Published var sitePermissions: [String: SitePermissionSettings] {
        didSet { saveCodable(sitePermissions, forKey: sitePermissionsKey) }
    }

    @Published var customSearchEngines: [CustomSearchEngine] {
        didSet {
            customSearchEnginesRevision &+= 1
            saveCodable(customSearchEngines, forKey: customSearchEnginesKey)
        }
    }

    @Published var globalDefaultSearchEngine: String? {
        didSet { defaults.set(globalDefaultSearchEngine, forKey: globalDefaultSearchEngineKey) }
    }

    @Published var customKeyboardShortcuts: [String: KeyChord] {
        didSet { saveCodable(customKeyboardShortcuts, forKey: customKeyboardShortcutsKey) }
    }

    @Published var tabAliveTimeout: TimeInterval {
        didSet { defaults.set(tabAliveTimeout, forKey: tabAliveTimeoutKey) }
    }

    @Published var tabRemovalTimeout: TimeInterval {
        didSet { defaults.set(tabRemovalTimeout, forKey: tabRemovalTimeoutKey) }
    }

    @Published var maxRecentTabs: Int {
        didSet { defaults.set(maxRecentTabs, forKey: maxRecentTabsKey) }
    }

    @Published var autoPiPEnabled: Bool {
        didSet { defaults.set(autoPiPEnabled, forKey: autoPiPEnabledKey) }
    }

    @Published var passwordsEnabled: Bool {
        didSet { defaults.set(passwordsEnabled, forKey: passwordsEnabledKey) }
    }

    @Published var passwordManagerProvider: PasswordManagerProviderKind {
        didSet { defaults.set(passwordManagerProvider.rawValue, forKey: passwordManagerProviderKey) }
    }

    @Published var passwordAutofillEnabled: Bool {
        didSet { defaults.set(passwordAutofillEnabled, forKey: passwordAutofillEnabledKey) }
    }

    @Published var passwordAutofillSubmitEnabled: Bool {
        didSet { defaults.set(passwordAutofillSubmitEnabled, forKey: passwordAutofillSubmitEnabledKey) }
    }

    @Published var passwordSavePromptsEnabled: Bool {
        didSet { defaults.set(passwordSavePromptsEnabled, forKey: passwordSavePromptsEnabledKey) }
    }

    @Published private(set) var suppressedPasswordSavePromptHosts: Set<String> {
        didSet { defaults.set(
            Array(suppressedPasswordSavePromptHosts).sorted(),
            forKey: suppressedPasswordSavePromptHostsKey
        ) }
    }

    @Published var pinchToZoomPageEnabled: Bool {
        didSet { defaults.set(pinchToZoomPageEnabled, forKey: pinchToZoomPageEnabledKey) }
    }

    @Published private(set) var siteZoomLevels: [String: Double] {
        didSet { saveCodable(siteZoomLevels, forKey: siteZoomLevelsKey) }
    }

    @Published var proxySubscriptions: [ProxySubscription] {
        didSet { saveCodable(proxySubscriptions, forKey: proxySubscriptionsKey) }
    }

    @Published var savedProxies: [SavedProxyProfile] {
        didSet {
            saveCodable(savedProxies, forKey: savedProxiesKey)
            notifySpacesUsingSavedProxies()
        }
    }

    private func notifySpacesUsingSavedProxies() {
        cacheLock.lock()
        let cachedSpaces = environmentSettingsCache
        cacheLock.unlock()

        for (spaceId, env) in cachedSpaces where env.isIsolationEnabled {
            if case .savedProxy = env.proxyBinding {
                notifySpaceEnvironmentSettingsChanged(for: spaceId)
            }
        }
    }

    @Published var agentInterfaceEnabled: Bool {
        didSet {
            defaults.set(agentInterfaceEnabled, forKey: agentInterfaceEnabledKey)
            AgentBridgeServer.shared.startIfEnabled()
        }
    }

    @Published var agentEdgeGlowEnabled: Bool {
        didSet {
            defaults.set(agentEdgeGlowEnabled, forKey: agentEdgeGlowEnabledKey)
        }
    }

    @Published var agentDefaultSpaceMode: AgentDefaultSpaceMode {
        didSet {
            defaults.set(agentDefaultSpaceMode.rawStorageValue, forKey: agentDefaultSpaceModeKey)
        }
    }

    @Published var webInspectorEnabled: Bool {
        didSet {
            defaults.set(webInspectorEnabled, forKey: webInspectorEnabledKey)
            NotificationCenter.default.post(
                name: .webInspectorSettingChanged,
                object: nil,
                userInfo: ["enabled": webInspectorEnabled]
            )
        }
    }

    @Published var hasCompletedOnboarding: Bool {
        didSet {
            defaults.set(hasCompletedOnboarding, forKey: hasCompletedOnboardingKey)
        }
    }

    var hasStoredOnboardingFlag: Bool {
        defaults.object(forKey: hasCompletedOnboardingKey) != nil
    }

    init() {
        autoUpdateEnabled = defaults.bool(forKey: autoUpdateKey)
        hasCompletedOnboarding = defaults.bool(forKey: hasCompletedOnboardingKey)
        let defaultWebInspectorEnabled = false
        webInspectorEnabled = defaults.object(forKey: webInspectorEnabledKey) as? Bool ?? defaultWebInspectorEnabled
        blockThirdPartyTrackers = defaults.object(forKey: trackingThirdPartyKey) as? Bool ?? true
        blockFingerprinting = defaults.object(forKey: fingerprintingKey) as? Bool ?? false
        adBlocking = defaults.object(forKey: adBlockingKey) as? Bool ?? true
        if let raw = defaults.string(forKey: cookiesPolicyKey),
           let policy = CookiesPolicy(rawValue: raw)
        {
            cookiesPolicy = policy
        } else {
            cookiesPolicy = .allowAll
        }

        sitePermissions =
            Self.loadCodable([String: SitePermissionSettings].self, key: sitePermissionsKey) ?? [:]

        customSearchEngines =
            Self.loadCodable([CustomSearchEngine].self, key: customSearchEnginesKey) ?? []

        globalDefaultSearchEngine = defaults.string(forKey: globalDefaultSearchEngineKey)

        customKeyboardShortcuts =
            Self.loadCodable([String: KeyChord].self, key: customKeyboardShortcutsKey) ?? [:]

        let supportedTimeouts: [TimeInterval] = [
            60 * 60,           // 1 hour
            6 * 60 * 60,       // 6 hours
            12 * 60 * 60,      // 12 hours
            24 * 60 * 60,      // 1 day
            2 * 24 * 60 * 60,  // 2 days
            365 * 24 * 60 * 60 // "Never" sentinel
        ]

        let hasStoredAlive = defaults.object(forKey: tabAliveTimeoutKey) != nil
        let aliveTimeoutValue = defaults.double(forKey: tabAliveTimeoutKey)
        let normalizedAlive = Self.normalizeTimeout(
            aliveTimeoutValue,
            defaultSeconds: 60 * 60,
            supported: supportedTimeouts
        )
        if !hasStoredAlive || aliveTimeoutValue != normalizedAlive {
            defaults.set(normalizedAlive, forKey: tabAliveTimeoutKey)
        }
        tabAliveTimeout = normalizedAlive

        let hasStoredRemoval = defaults.object(forKey: tabRemovalTimeoutKey) != nil
        let removalTimeoutValue = defaults.double(forKey: tabRemovalTimeoutKey)
        let normalizedRemoval = Self.normalizeTimeout(
            removalTimeoutValue,
            defaultSeconds: 24 * 60 * 60,
            supported: supportedTimeouts
        )
        if !hasStoredRemoval || removalTimeoutValue != normalizedRemoval {
            defaults.set(normalizedRemoval, forKey: tabRemovalTimeoutKey)
        }
        tabRemovalTimeout = normalizedRemoval

        let maxRecentTabsValue = defaults.integer(forKey: maxRecentTabsKey)
        maxRecentTabs = maxRecentTabsValue == 0 ? 5 : maxRecentTabsValue

        autoPiPEnabled = defaults.object(forKey: autoPiPEnabledKey) as? Bool ?? true
        passwordsEnabled = defaults.object(forKey: passwordsEnabledKey) as? Bool ?? true
        if let raw = defaults.string(forKey: passwordManagerProviderKey) {
            // Legacy raw values: "vellum" (codename) and "llino" (misspelling).
            let normalized: String
            switch raw {
            case "vellum", "llino":
                normalized = "lino"
            default:
                normalized = raw
            }
            passwordManagerProvider = PasswordManagerProviderKind(rawValue: normalized) ?? .lino
        } else {
            passwordManagerProvider = .lino
        }
        passwordAutofillEnabled = defaults.object(forKey: passwordAutofillEnabledKey) as? Bool ?? true
        passwordAutofillSubmitEnabled = defaults.object(forKey: passwordAutofillSubmitEnabledKey) as? Bool ?? false
        passwordSavePromptsEnabled = defaults.object(forKey: passwordSavePromptsEnabledKey) as? Bool ?? true
        suppressedPasswordSavePromptHosts = Set(defaults
            .stringArray(forKey: suppressedPasswordSavePromptHostsKey) ?? [])
        pinchToZoomPageEnabled = defaults.object(forKey: pinchToZoomPageEnabledKey) as? Bool ?? false
        siteZoomLevels = Self.loadCodable([String: Double].self, key: siteZoomLevelsKey) ?? [:]
        proxySubscriptions =
            Self.loadCodable([ProxySubscription].self, key: proxySubscriptionsKey) ?? []
        savedProxies =
            Self.loadCodable([SavedProxyProfile].self, key: savedProxiesKey) ?? []
        agentInterfaceEnabled = defaults.object(forKey: agentInterfaceEnabledKey) as? Bool ?? true
        agentEdgeGlowEnabled = defaults.object(forKey: agentEdgeGlowEnabledKey) as? Bool ?? true
        if let rawMode = defaults.string(forKey: agentDefaultSpaceModeKey) {
            agentDefaultSpaceMode = AgentDefaultSpaceMode(rawStorageValue: rawMode)
        } else if let legacySpaceID = defaults.string(forKey: legacyDefaultAgentSpaceIDKey),
                  let uuid = UUID(uuidString: legacySpaceID)
        {
            agentDefaultSpaceMode = .specific(uuid)
            defaults.set(agentDefaultSpaceMode.rawStorageValue, forKey: agentDefaultSpaceModeKey)
        } else {
            agentDefaultSpaceMode = .ask
        }
    }

    // MARK: - Per-container helpers

    func defaultSearchEngineId(for containerId: UUID) -> String? {
        defaults.string(forKey: keyForDefaultSearch(for: containerId))
    }

    func setDefaultSearchEngineId(_ id: String?, for containerId: UUID) {
        defaults.set(id, forKey: keyForDefaultSearch(for: containerId))
        objectWillChange.send()
    }

    func defaultAIEngineId(for containerId: UUID) -> String? {
        defaults.string(forKey: keyForDefaultAI(for: containerId))
    }

    func setDefaultAIEngineId(_ id: String?, for containerId: UUID) {
        defaults.set(id, forKey: keyForDefaultAI(for: containerId))
        objectWillChange.send()
    }

    func autoClearTabsAfter(for containerId: UUID) -> AutoClearTabsAfter {
        if let raw = defaults.string(forKey: keyForAutoClear(for: containerId)),
           let value = AutoClearTabsAfter(rawValue: raw)
        {
            return value
        }
        return .never
    }

    func setAutoClearTabsAfter(_ value: AutoClearTabsAfter, for containerId: UUID) {
        defaults.set(value.rawValue, forKey: keyForAutoClear(for: containerId))
        objectWillChange.send()
    }

    private func invalidatePrivacyCache() {
        cacheLock.lock()
        privacySettingsCache.removeAll()
        cacheLock.unlock()
    }

    func privacySettings(for containerId: UUID) -> SpacePrivacySettings {
        cacheLock.lock()
        if let cached = privacySettingsCache[containerId] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let resolved = Self.loadCodable(SpacePrivacySettings.self, key: keyForPrivacySettings(for: containerId))
            ?? legacyPrivacySettings

        cacheLock.lock()
        privacySettingsCache[containerId] = resolved
        cacheLock.unlock()
        return resolved
    }

    func setPrivacySettings(_ value: SpacePrivacySettings, for containerId: UUID) {
        cacheLock.lock()
        privacySettingsCache[containerId] = value
        cacheLock.unlock()
        saveCodable(value, forKey: keyForPrivacySettings(for: containerId))
        objectWillChange.send()
    }

    func notifySpacePrivacySettingsChanged(for containerId: UUID, reloadTabs: Bool = false) {
        NotificationCenter.default.post(
            name: .spacePrivacySettingsChanged,
            object: nil,
            userInfo: [
                "containerId": containerId,
                "reloadTabs": reloadTabs
            ]
        )
    }

    func setAdBlockDomainAllowed(
        _ allowed: Bool,
        host: String,
        for containerId: UUID,
        reloadTabs: Bool = true
    ) {
        var updated = privacySettings(for: containerId)
        updated.adBlock.setDomainAllowed(allowed, host: host)
        setPrivacySettings(updated, for: containerId)
        notifySpacePrivacySettingsChanged(for: containerId, reloadTabs: reloadTabs)
    }

    func environmentSettings(for containerId: UUID) -> SpaceEnvironmentSettings {
        cacheLock.lock()
        if let cached = environmentSettingsCache[containerId] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let resolved = Self.loadCodable(SpaceEnvironmentSettings.self, key: keyForEnvironmentSettings(for: containerId))
            ?? SpaceEnvironmentSettings.defaultSettings(for: containerId)

        cacheLock.lock()
        environmentSettingsCache[containerId] = resolved
        cacheLock.unlock()
        return resolved
    }

    func setEnvironmentSettings(_ value: SpaceEnvironmentSettings, for containerId: UUID) {
        cacheLock.lock()
        environmentSettingsCache[containerId] = value
        cacheLock.unlock()
        saveCodable(value, forKey: keyForEnvironmentSettings(for: containerId))
        objectWillChange.send()
    }

    private var inFlightTimezoneResolutions: Set<UUID> = []

    func resolveProxyTimezoneIfNeeded(for containerId: UUID) {
        let current = environmentSettings(for: containerId)
        guard current.isIsolationEnabled,
              case .followProxy = current.timezoneMode,
              current.resolvedProxyTimezone == nil
        else {
            return
        }

        cacheLock.lock()
        let alreadyInFlight = inFlightTimezoneResolutions.contains(containerId)
        if !alreadyInFlight {
            inFlightTimezoneResolutions.insert(containerId)
        }
        cacheLock.unlock()
        guard !alreadyInFlight else { return }

        let binding = current.proxyBinding
        let saved = savedProxies
        Task {
            let result = await SingBoxManager.shared.testConnection(for: binding, savedProxies: saved)
            await MainActor.run {
                self.cacheLock.lock()
                self.inFlightTimezoneResolutions.remove(containerId)
                self.cacheLock.unlock()

                guard let result, let timezone = result.timezone, !timezone.isEmpty else { return }
                var latest = self.environmentSettings(for: containerId)
                guard latest.isIsolationEnabled,
                      case .followProxy = latest.timezoneMode,
                      latest.resolvedProxyTimezone == nil,
                      latest.proxyBinding == binding
                else {
                    return
                }
                latest.resolvedProxyTimezone = timezone
                latest.resolvedProxyCountryCode = result.countryCode
                self.setEnvironmentSettings(latest, for: containerId)
                self.notifySpaceEnvironmentSettingsChanged(for: containerId, reloadTabs: true)
            }
        }
    }

    func notifySpaceEnvironmentSettingsChanged(for containerId: UUID, reloadTabs: Bool = false) {
        NotificationCenter.default.post(
            name: .spaceEnvironmentSettingsChanged,
            object: nil,
            userInfo: [
                "containerId": containerId,
                "reloadTabs": reloadTabs
            ]
        )
    }

    func removeContainerSettings(for containerId: UUID) {
        cacheLock.lock()
        privacySettingsCache.removeValue(forKey: containerId)
        environmentSettingsCache.removeValue(forKey: containerId)
        cacheLock.unlock()
        defaults.removeObject(forKey: keyForDefaultSearch(for: containerId))
        defaults.removeObject(forKey: keyForDefaultAI(for: containerId))
        defaults.removeObject(forKey: keyForAutoClear(for: containerId))
        defaults.removeObject(forKey: keyForPrivacySettings(for: containerId))
        defaults.removeObject(forKey: keyForEnvironmentSettings(for: containerId))
        objectWillChange.send()
    }

    // MARK: - Permissions

    func upsertSitePermission(_ permission: SitePermissionSettings) {
        var copy = sitePermissions
        copy[permission.host] = permission
        sitePermissions = copy
    }

    func removeSitePermission(host: String) {
        var copy = sitePermissions
        copy.removeValue(forKey: host)
        sitePermissions = copy
    }

    // MARK: - Custom Search Engines

    func addCustomSearchEngine(_ engine: CustomSearchEngine) {
        var engines = customSearchEngines
        engines.append(engine)
        customSearchEngines = engines
    }

    func removeCustomSearchEngine(withId id: String) {
        customSearchEngines = customSearchEngines.filter { $0.id != id }
    }

    func updateCustomSearchEngine(_ engine: CustomSearchEngine) {
        var engines = customSearchEngines
        if let index = engines.firstIndex(where: { $0.id == engine.id }) {
            engines[index] = engine
            customSearchEngines = engines
        }
    }

    // MARK: - Custom Keyboard Shortcuts

    func setCustomKeyboardShortcut(id: String, keyChord: KeyChord) {
        var shortcuts = customKeyboardShortcuts
        shortcuts[id] = keyChord
        customKeyboardShortcuts = shortcuts
    }

    func removeCustomKeyboardShortcut(id: String) {
        var shortcuts = customKeyboardShortcuts
        shortcuts.removeValue(forKey: id)
        customKeyboardShortcuts = shortcuts
    }

    // MARK: - Password prompts

    func suppressPasswordSavePrompts(for host: String) {
        let normalizedHost = PasswordManagerService.normalizeHost(host)
        guard !normalizedHost.isEmpty else { return }
        suppressedPasswordSavePromptHosts.insert(normalizedHost)
    }

    func allowPasswordSavePrompts(for host: String) {
        let normalizedHost = PasswordManagerService.normalizeHost(host)
        guard !normalizedHost.isEmpty else { return }
        suppressedPasswordSavePromptHosts.remove(normalizedHost)
    }

    func allowsPasswordSavePrompts(for host: String) -> Bool {
        let normalizedHost = PasswordManagerService.normalizeHost(host)
        guard !normalizedHost.isEmpty else { return true }
        return !suppressedPasswordSavePromptHosts.contains(normalizedHost)
    }

    // MARK: - Page Zoom

    func siteZoomLevel(for url: URL?) -> CGFloat {
        guard let url, let host = PasswordManagerService.normalizedHost(from: url),
              let saved = siteZoomLevels[host]
        else {
            return 1.0
        }
        return BrowserPage.clampPageZoom(CGFloat(saved))
    }

    func setSiteZoomLevel(_ zoom: CGFloat, for url: URL?) {
        guard let url, let host = PasswordManagerService.normalizedHost(from: url) else {
            return
        }
        let clamped = BrowserPage.clampPageZoom(zoom)
        if abs(clamped - 1.0) < 0.005 {
            if siteZoomLevels[host] != nil {
                siteZoomLevels.removeValue(forKey: host)
            }
        } else {
            siteZoomLevels[host] = Double(clamped)
        }
    }

    // MARK: - Codable helpers

    private func saveCodable(_ value: some Encodable, forKey key: String) {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func loadCodable<T: Decodable>(_ type: T.Type, key: String) -> T? {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Normalization helpers

    private static func normalizeTimeout(
        _ raw: TimeInterval,
        defaultSeconds: TimeInterval,
        supported: [TimeInterval]
    ) -> TimeInterval {
        let value: TimeInterval = raw == 0 ? defaultSeconds : raw

        if supported.contains(value) {
            return value
        }

        return supported.min { lhs, rhs in
            abs(lhs - value) < abs(rhs - value)
        } ?? defaultSeconds
    }

    private var legacyPrivacySettings: SpacePrivacySettings {
        SpacePrivacySettings(
            blockThirdPartyTrackers: blockThirdPartyTrackers,
            blockFingerprinting: blockFingerprinting,
            adBlocking: adBlocking,
            cookiesPolicy: cookiesPolicy
        )
    }
}
