import Foundation

struct SpaceAdBlockSettings: Codable, Equatable, Hashable {
    var enabled: Bool
    var blockRegional: Bool
    var blockAnnoyances: Bool
    var allowedDomains: [String]

    init(
        enabled: Bool = true,
        blockRegional: Bool = true,
        blockAnnoyances: Bool = false,
        allowedDomains: [String] = []
    ) {
        self.enabled = enabled
        self.blockRegional = blockRegional
        self.blockAnnoyances = blockAnnoyances
        self.allowedDomains = Self.normalizedDomains(allowedDomains)
    }

    enum CodingKeys: String, CodingKey {
        case enabled
        case blockRegional
        case blockAnnoyances
        case allowedDomains
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        blockRegional = try container.decodeIfPresent(Bool.self, forKey: .blockRegional) ?? true
        blockAnnoyances = try container.decodeIfPresent(Bool.self, forKey: .blockAnnoyances) ?? false
        let decodedDomains = try container.decodeIfPresent([String].self, forKey: .allowedDomains) ?? []
        allowedDomains = Self.normalizedDomains(decodedDomains)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(blockRegional, forKey: .blockRegional)
        try container.encode(blockAnnoyances, forKey: .blockAnnoyances)
        try container.encode(Self.normalizedDomains(allowedDomains), forKey: .allowedDomains)
    }

    static func normalizeDomain(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }
        if let schemeRange = value.range(of: "://") {
            value = String(value[schemeRange.upperBound...])
        }
        if let slashIndex = value.firstIndex(of: "/") {
            value = String(value[..<slashIndex])
        }
        if let colonIndex = value.firstIndex(of: ":") {
            value = String(value[..<colonIndex])
        }
        while value.hasPrefix(".") {
            value.removeFirst()
        }
        while value.hasSuffix(".") {
            value.removeLast()
        }
        if value.hasPrefix("www."), value.count > 4 {
            value = String(value.dropFirst(4))
        }
        guard !value.isEmpty, !value.contains(" ") else { return nil }
        return value
    }

    static func normalizedDomains(_ domains: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for domain in domains {
            if let normalized = normalizeDomain(domain), seen.insert(normalized).inserted {
                result.append(normalized)
            }
        }
        return result.sorted()
    }

    func isDomainAllowed(for url: URL?) -> Bool {
        guard let host = url?.host, let normalizedHost = Self.normalizeDomain(host) else {
            return false
        }
        return isHostAllowed(normalizedHost)
    }

    func isHostAllowed(_ rawHost: String) -> Bool {
        guard let normalizedHost = Self.normalizeDomain(rawHost), !allowedDomains.isEmpty else {
            return false
        }
        for allowed in allowedDomains {
            if normalizedHost == allowed || normalizedHost.hasSuffix(".\(allowed)") {
                return true
            }
        }
        return false
    }

    mutating func setDomainAllowed(_ allowed: Bool, host: String) {
        guard let normalized = Self.normalizeDomain(host) else { return }
        if allowed {
            if !allowedDomains.contains(normalized) {
                allowedDomains.append(normalized)
                allowedDomains = Self.normalizedDomains(allowedDomains)
            }
        } else {
            allowedDomains.removeAll { entry in
                entry == normalized || normalized.hasSuffix(".\(entry)")
            }
        }
    }
}

struct SpacePrivacySettings: Codable, Equatable, Hashable {
    var blockThirdPartyTrackers: Bool
    var blockFingerprinting: Bool
    var adBlock: SpaceAdBlockSettings
    var cookiesPolicy: CookiesPolicy

    init(
        blockThirdPartyTrackers: Bool = true,
        blockFingerprinting: Bool = false,
        adBlocking: Bool = true,
        adBlock: SpaceAdBlockSettings? = nil,
        cookiesPolicy: CookiesPolicy = .allowAll
    ) {
        self.blockThirdPartyTrackers = blockThirdPartyTrackers
        self.blockFingerprinting = blockFingerprinting
        self.adBlock = adBlock ?? SpaceAdBlockSettings(enabled: adBlocking)
        self.cookiesPolicy = cookiesPolicy
    }

    var adBlocking: Bool {
        get { adBlock.enabled }
        set { adBlock.enabled = newValue }
    }

    enum CodingKeys: String, CodingKey {
        case blockThirdPartyTrackers
        case blockFingerprinting
        case adBlocking
        case adBlock
        case cookiesPolicy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        blockThirdPartyTrackers = try container.decodeIfPresent(Bool.self, forKey: .blockThirdPartyTrackers) ?? true
        blockFingerprinting = try container.decodeIfPresent(Bool.self, forKey: .blockFingerprinting) ?? false
        cookiesPolicy = try container.decodeIfPresent(CookiesPolicy.self, forKey: .cookiesPolicy) ?? .allowAll

        if let nestedAdBlock = try container.decodeIfPresent(SpaceAdBlockSettings.self, forKey: .adBlock) {
            adBlock = nestedAdBlock
        } else {
            let legacyAdBlocking = try container.decodeIfPresent(Bool.self, forKey: .adBlocking) ?? true
            adBlock = SpaceAdBlockSettings(enabled: legacyAdBlocking)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(blockThirdPartyTrackers, forKey: .blockThirdPartyTrackers)
        try container.encode(blockFingerprinting, forKey: .blockFingerprinting)
        try container.encode(adBlock, forKey: .adBlock)
        try container.encode(cookiesPolicy, forKey: .cookiesPolicy)
    }
}
