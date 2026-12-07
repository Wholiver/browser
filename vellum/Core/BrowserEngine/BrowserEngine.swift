import Foundation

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

    static func vellumDefault(
        userScripts: [BrowserUserScript],
        privacySettings: SpacePrivacySettings,
        environmentSettings: SpaceEnvironmentSettings = SpaceEnvironmentSettings()
    ) -> BrowserPageConfiguration {
        let effectiveUA = environmentSettings.effectivePreset?.userAgent
            ?? MacDevicePreset.defaultChromiumUA
        return BrowserPageConfiguration(
            userAgent: effectiveUA,
            allowsPictureInPicture: true,
            allowsJavaScript: true,
            allowsJavaScriptWindowsAutomatically: false,
            allowsAirPlayForMediaPlayback: true,
            allowsInspectableDebugging: SettingsStore.shared.webInspectorEnabled,
            allowsBackForwardNavigationGestures: true,
            mediaPlaybackRequiresUserAction: false,
            scriptMessageNames: ["listener", "linkHover", "mediaEvent", "passwordManager", "passkey", "themeColor"],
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

    @MainActor
    func initializeIfNeeded() {
        let runtime = VellumCEFRuntime.shared
        guard !runtime.isInitialized else { return }
        let extensionPaths = ExtensionManagerService.shared.activeStartupExtensionPaths()
        runtime.configureExtensionDirectories(extensionPaths)
        _ = runtime.initializeIfNeeded()
    }

    @MainActor
    func shutdown() {
        profileCacheLock.lock()
        profileCache.removeAll()
        profileCacheLock.unlock()
        VellumCEFRuntime.shared.shutdown()
    }

    func makeProfile(identifier: UUID, isPrivate: Bool) -> BrowserEngineProfile {
        if Thread.isMainThread, !VellumCEFRuntime.shared.isInitialized {
            MainActor.assumeIsolated {
                initializeIfNeeded()
            }
        }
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

    /// Releases the cached ephemeral context when a private window/space closes.
    func releasePrivateProfile(identifier: UUID) {
        let key = ProfileKey(identifier: identifier, isPrivate: true)
        profileCacheLock.lock()
        profileCache.removeValue(forKey: key)
        profileCacheLock.unlock()
    }

    /// Initializes the CEF runtime and warms the active Space profile once after launch.
    @MainActor
    func prewarmIfNeeded(spaceID: UUID?) {
        guard !hasPrewarmed else { return }
        hasPrewarmed = true
        initializeIfNeeded()
        if let spaceID {
            _ = makeProfile(identifier: spaceID, isPrivate: false)
        }
    }

    func makePage(
        profile: BrowserEngineProfile,
        configuration: BrowserPageConfiguration,
        delegate: BrowserPageDelegate?,
        initialURL: URL? = nil
    ) -> BrowserPage {
        BrowserPage(
            profile: profile,
            configuration: configuration,
            delegate: delegate,
            initialURL: initialURL
        )
    }
}
