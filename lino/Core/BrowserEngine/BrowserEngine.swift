import Foundation
@preconcurrency import WebKit

struct BrowserPageConfiguration {
    let userAgent: String?
    let allowsPictureInPicture: Bool
    let allowsJavaScript: Bool
    let allowsJavaScriptWindowsAutomatically: Bool
    let allowsAirPlayForMediaPlayback: Bool
    let allowsInspectableDebugging: Bool
    let allowsBackForwardNavigationGestures: Bool
    let mediaPlaybackRequiresUserAction: Bool
    let scriptMessageNames: [String]
    let userScripts: [BrowserUserScript]
    let privacySettings: SpacePrivacySettings
    let environmentSettings: SpaceEnvironmentSettings

    static func linoDefault(
        userScripts: [BrowserUserScript],
        privacySettings: SpacePrivacySettings,
        environmentSettings: SpaceEnvironmentSettings = SpaceEnvironmentSettings()
    ) -> BrowserPageConfiguration {
        let effectiveUA = environmentSettings.effectivePreset?.userAgent
            ?? MacDevicePreset.defaultSafariUA
        return BrowserPageConfiguration(
            userAgent: effectiveUA,
            allowsPictureInPicture: true,
            allowsJavaScript: true,
            allowsJavaScriptWindowsAutomatically: true,
            allowsAirPlayForMediaPlayback: true,
            allowsInspectableDebugging: SettingsStore.shared.webInspectorEnabled,
            allowsBackForwardNavigationGestures: true,
            mediaPlaybackRequiresUserAction: false,
            scriptMessageNames: ["listener", "linkHover", "mediaEvent", "themeColor"],
            userScripts: userScripts,
            privacySettings: privacySettings,
            environmentSettings: environmentSettings
        )
    }
}

final class BrowserEngine {
    private struct ProfileKey: Hashable {
        let identifier: UUID
        let isPrivate: Bool
    }

    static let shared = BrowserEngine()
    private let profileCacheLock = NSLock()
    private var profileCache: [ProfileKey: BrowserEngineProfile] = [:]
    private var hasPrewarmed = false

    /// Shared across non-private Spaces so WebKit can coalesce GPU / content processes
    /// instead of spawning a fresh helper stack per configuration.
    private let sharedProcessPool = WKProcessPool()
    /// Isolated pool for private windows so ephemeral sessions never share workers.
    private let privateProcessPool = WKProcessPool()

    func processPool(isPrivate: Bool) -> WKProcessPool {
        isPrivate ? privateProcessPool : sharedProcessPool
    }

    @MainActor
    func initializeIfNeeded() {
        // Apple WebKit initializes lazily on demand; nothing required here.
    }

    @MainActor
    func shutdown() {
        profileCacheLock.lock()
        profileCache.removeAll()
        profileCacheLock.unlock()
        hasPrewarmed = false
    }

    func makeProfile(identifier: UUID, isPrivate: Bool) -> BrowserEngineProfile {
        let key = ProfileKey(identifier: identifier, isPrivate: isPrivate)
        profileCacheLock.lock()
        defer { profileCacheLock.unlock() }

        if let profile = profileCache[key] {
            return profile
        }

        let profile = BrowserEngineProfile(identifier: identifier, isPrivate: isPrivate)
        profileCache[key] = profile
        return profile
    }

    /// Releases the cached ephemeral data store when a private window/space closes.
    func releasePrivateProfile(identifier: UUID) {
        let key = ProfileKey(identifier: identifier, isPrivate: true)
        profileCacheLock.lock()
        profileCache.removeValue(forKey: key)
        profileCacheLock.unlock()
    }

    /// Prewarms the active Space profile and agent script cache once after launch.
    @MainActor
    func prewarmIfNeeded(spaceID: UUID?) {
        guard !hasPrewarmed else { return }
        hasPrewarmed = true
        AgentRuntimeScriptStore.precompile()
        if let spaceID {
            _ = makeProfile(identifier: spaceID, isPrivate: false)
            AdBlockEngine.shared.prewarm(for: SettingsStore.shared.privacySettings(for: spaceID))
        }
    }

    func makePage(
        profile: BrowserEngineProfile,
        configuration: BrowserPageConfiguration,
        delegate: BrowserPageDelegate?,
        initialURL: URL? = nil,
        initialLiteMode: Bool = false
    ) -> BrowserPage {
        BrowserPage(
            profile: profile,
            configuration: configuration,
            delegate: delegate,
            initialURL: initialURL,
            initialLiteMode: initialLiteMode
        )
    }
}
