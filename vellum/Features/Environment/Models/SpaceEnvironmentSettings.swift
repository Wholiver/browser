import Foundation

struct StartupTabItem: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var urlString: String
    var isEnabled: Bool

    init(id: UUID = UUID(), urlString: String, isEnabled: Bool = true) {
        self.id = id
        self.urlString = urlString
        self.isEnabled = isEnabled
    }
}

enum TimezoneMode: Codable, Equatable, Hashable {
    case followProxy
    case system
    case custom(String)

    var displayLabel: String {
        switch self {
        case .followProxy:
            return "Follow Proxy"
        case .system:
            return "System Default"
        case .custom(let tz):
            return tz
        }
    }
}

enum LanguageMode: Codable, Equatable, Hashable {
    case followTimezone
    case system
    case custom([String])

    var displayLabel: String {
        switch self {
        case .followTimezone:
            return "Match Timezone"
        case .system:
            return "System Default"
        case .custom(let langs):
            return langs.first ?? "en-US"
        }
    }
}

enum SpaceProxyBinding: Codable, Equatable, Hashable {
    case system
    case direct(bypassSystemProxy: Bool)
    case node(ProxyNode)
    case savedProxy(UUID)

    var displayLabel: String {
        switch self {
        case .system:
            return "System Proxy"
        case .direct(let bypass):
            return bypass ? "Direct (Bypass TUN / System)" : "Direct"
        case .node(let node):
            return node.name
        case .savedProxy(let id):
            return "Saved Proxy (\(id.uuidString.prefix(6)))"
        }
    }

    var requiresSingBox: Bool {
        switch self {
        case .system:
            return false
        case .direct(let bypass):
            return bypass
        case .node, .savedProxy:
            return true
        }
    }
}

struct SpaceEnvironmentSettings: Codable, Equatable, Hashable {
    var isIsolationEnabled: Bool
    var devicePresetId: String
    var isEphemeral: Bool
    var timezoneMode: TimezoneMode
    var languageMode: LanguageMode
    var fontIsolationEnabled: Bool
    var preventWebRTCLeak: Bool
    var startupURLs: [StartupTabItem]
    var proxyBinding: SpaceProxyBinding
    var resolvedProxyTimezone: String?
    var resolvedProxyCountryCode: String?

    init(
        isIsolationEnabled: Bool = false,
        devicePresetId: String = MacDevicePreset.allPresets[0].id,
        isEphemeral: Bool = false,
        timezoneMode: TimezoneMode = .followProxy,
        languageMode: LanguageMode = .followTimezone,
        fontIsolationEnabled: Bool = true,
        preventWebRTCLeak: Bool = true,
        startupURLs: [StartupTabItem] = [],
        proxyBinding: SpaceProxyBinding = .system,
        resolvedProxyTimezone: String? = nil,
        resolvedProxyCountryCode: String? = nil
    ) {
        self.isIsolationEnabled = isIsolationEnabled
        self.devicePresetId = devicePresetId
        self.isEphemeral = isEphemeral
        self.timezoneMode = timezoneMode
        self.languageMode = languageMode
        self.fontIsolationEnabled = fontIsolationEnabled
        self.preventWebRTCLeak = preventWebRTCLeak
        self.startupURLs = startupURLs
        self.proxyBinding = proxyBinding
        self.resolvedProxyTimezone = resolvedProxyTimezone
        self.resolvedProxyCountryCode = resolvedProxyCountryCode
    }

    static func defaultSettings(for spaceId: UUID) -> SpaceEnvironmentSettings {
        SpaceEnvironmentSettings(
            isIsolationEnabled: false,
            devicePresetId: MacDevicePreset.defaultPreset(for: spaceId).id
        )
    }

    var effectivePreset: MacDevicePreset? {
        guard isIsolationEnabled else { return nil }
        return MacDevicePreset.preset(withId: devicePresetId)
    }

    var effectiveTimezone: String? {
        guard isIsolationEnabled else { return nil }
        switch timezoneMode {
        case .system:
            return nil
        case .followProxy:
            return resolvedProxyTimezone
        case .custom(let tz):
            return tz
        }
    }

    var effectiveLanguages: [String]? {
        guard isIsolationEnabled else { return nil }
        switch languageMode {
        case .system:
            return nil
        case .followTimezone:
            if let tz = effectiveTimezone {
                return Self.languages(forTimezone: tz)
            }
            return ["en-US", "en"]
        case .custom(let langs):
            return langs.isEmpty ? ["en-US", "en"] : langs
        }
    }

    static func languages(forTimezone tz: String) -> [String] {
        let lower = tz.lowercased()
        if lower.hasPrefix("asia/tokyo") {
            return ["ja-JP", "ja", "en-US", "en"]
        }
        if lower.hasPrefix("asia/seoul") {
            return ["ko-KR", "ko", "en-US", "en"]
        }
        if lower.hasPrefix("asia/shanghai") || lower.hasPrefix("asia/chongqing") || lower.hasPrefix("asia/harbin") {
            return ["zh-CN", "zh", "en-US", "en"]
        }
        if lower.hasPrefix("asia/taipei") || lower.hasPrefix("asia/hong_kong") || lower.hasPrefix("asia/macau") {
            return ["zh-TW", "zh-HK", "zh", "en-US", "en"]
        }
        if lower.hasPrefix("asia/singapore") {
            return ["en-SG", "en-US", "zh-CN"]
        }
        if lower.hasPrefix("europe/london") {
            return ["en-GB", "en-US", "en"]
        }
        if lower.hasPrefix("europe/berlin") || lower.hasPrefix("europe/zurich") || lower.hasPrefix("europe/vienna") {
            return ["de-DE", "de", "en-US", "en"]
        }
        if lower.hasPrefix("europe/paris") {
            return ["fr-FR", "fr", "en-US", "en"]
        }
        return ["en-US", "en"]
    }
}
