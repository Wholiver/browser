import Foundation

enum AdBlockBucket: String, CaseIterable, Codable, Hashable, Identifiable {
    case ads
    case privacy
    case regional
    case annoyances

    var id: String { rawValue }

    var displayNameKey: String {
        switch self {
        case .ads: return "Ads"
        case .privacy: return "Trackers & Analytics"
        case .regional: return "Chinese Regional"
        case .annoyances: return "Annoyances"
        }
    }

    /// Upstream AdGuard Safari-optimized filter list sources.
    var sources: [AdBlockFilterSource] {
        switch self {
        case .ads:
            return [
                AdBlockFilterSource(
                    id: "2_optimized",
                    url: URL(string: "https://filters.adtidy.org/extension/safari/filters/2_optimized.txt")!
                ),
                AdBlockFilterSource(
                    id: "204_optimized",
                    url: URL(string: "https://filters.adtidy.org/extension/safari/filters/204_optimized.txt")!
                )
            ]
        case .privacy:
            return [
                AdBlockFilterSource(
                    id: "3_optimized",
                    url: URL(string: "https://filters.adtidy.org/extension/safari/filters/3_optimized.txt")!
                ),
                AdBlockFilterSource(
                    id: "118_optimized",
                    url: URL(string: "https://filters.adtidy.org/extension/safari/filters/118_optimized.txt")!
                )
            ]
        case .regional:
            return [
                AdBlockFilterSource(
                    id: "224_optimized",
                    url: URL(string: "https://filters.adtidy.org/extension/safari/filters/224_optimized.txt")!
                )
            ]
        case .annoyances:
            return [
                AdBlockFilterSource(
                    id: "14_optimized",
                    url: URL(string: "https://filters.adtidy.org/extension/safari/filters/14_optimized.txt")!
                )
            ]
        }
    }

    static func activeBuckets(for settings: SpacePrivacySettings) -> [AdBlockBucket] {
        guard settings.adBlock.enabled else { return [] }
        var buckets: [AdBlockBucket] = [.ads]
        if settings.blockThirdPartyTrackers {
            buckets.append(.privacy)
        }
        if settings.adBlock.blockRegional {
            buckets.append(.regional)
        }
        if settings.adBlock.blockAnnoyances {
            buckets.append(.annoyances)
        }
        return buckets
    }
}

struct AdBlockFilterSource: Hashable {
    let id: String
    let url: URL
}

struct AdBlockCategoryMask: OptionSet, Hashable, Codable {
    let rawValue: Int

    static let ads = AdBlockCategoryMask(rawValue: 1 << 0)
    static let privacy = AdBlockCategoryMask(rawValue: 1 << 1)
    static let regional = AdBlockCategoryMask(rawValue: 1 << 2)
    static let annoyances = AdBlockCategoryMask(rawValue: 1 << 3)

    static let `default`: AdBlockCategoryMask = [.ads, .privacy, .regional]

    init(rawValue: Int) {
        self.rawValue = rawValue
    }

    init(privacySettings: SpacePrivacySettings) {
        var mask: AdBlockCategoryMask = []
        if privacySettings.adBlock.enabled {
            mask.insert(.ads)
            if privacySettings.blockThirdPartyTrackers {
                mask.insert(.privacy)
            }
            if privacySettings.adBlock.blockRegional {
                mask.insert(.regional)
            }
            if privacySettings.adBlock.blockAnnoyances {
                mask.insert(.annoyances)
            }
        }
        self = mask
    }

    var buckets: [AdBlockBucket] {
        var result: [AdBlockBucket] = []
        if contains(.ads) { result.append(.ads) }
        if contains(.privacy) { result.append(.privacy) }
        if contains(.regional) { result.append(.regional) }
        if contains(.annoyances) { result.append(.annoyances) }
        return result
    }

    var storageKey: String {
        "mask-\(rawValue)"
    }
}

struct AdBlockMetadata: Codable, Equatable {
    /// v7: broader CNAME-subdomain prune across privacy lists (shrink 50–75MB content-rule DFAs).
    static let currentCompilerVersion = 7

    var compilerVersion: Int
    var lastUpdated: Date?
    var lastAttemptedUpdate: Date?
    var etags: [String: String]
    var lastModified: [String: String]
    var bucketHashes: [String: String]
    var maskHashes: [String: String]
    var maskSafariRuleCounts: [String: Int]
    var bucketSafariRuleCounts: [String: Int]
    var bucketAdvancedRuleCounts: [String: Int]

    enum CodingKeys: String, CodingKey {
        case compilerVersion
        case lastUpdated
        case lastAttemptedUpdate
        case etags
        case lastModified
        case bucketHashes
        case maskHashes
        case maskSafariRuleCounts
        case bucketSafariRuleCounts
        case bucketAdvancedRuleCounts
    }

    init(
        compilerVersion: Int = 0,
        lastUpdated: Date? = nil,
        lastAttemptedUpdate: Date? = nil,
        etags: [String: String] = [:],
        lastModified: [String: String] = [:],
        bucketHashes: [String: String] = [:],
        maskHashes: [String: String] = [:],
        maskSafariRuleCounts: [String: Int] = [:],
        bucketSafariRuleCounts: [String: Int] = [:],
        bucketAdvancedRuleCounts: [String: Int] = [:]
    ) {
        self.compilerVersion = compilerVersion
        self.lastUpdated = lastUpdated
        self.lastAttemptedUpdate = lastAttemptedUpdate
        self.etags = etags
        self.lastModified = lastModified
        self.bucketHashes = bucketHashes
        self.maskHashes = maskHashes
        self.maskSafariRuleCounts = maskSafariRuleCounts
        self.bucketSafariRuleCounts = bucketSafariRuleCounts
        self.bucketAdvancedRuleCounts = bucketAdvancedRuleCounts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        compilerVersion = try container.decodeIfPresent(Int.self, forKey: .compilerVersion) ?? 0
        lastUpdated = try container.decodeIfPresent(Date.self, forKey: .lastUpdated)
        lastAttemptedUpdate = try container.decodeIfPresent(Date.self, forKey: .lastAttemptedUpdate)
        etags = try container.decodeIfPresent([String: String].self, forKey: .etags) ?? [:]
        lastModified = try container.decodeIfPresent([String: String].self, forKey: .lastModified) ?? [:]
        bucketHashes = try container.decodeIfPresent([String: String].self, forKey: .bucketHashes) ?? [:]
        maskHashes = try container.decodeIfPresent([String: String].self, forKey: .maskHashes) ?? [:]
        maskSafariRuleCounts = try container.decodeIfPresent([String: Int].self, forKey: .maskSafariRuleCounts) ?? [:]
        bucketSafariRuleCounts = try container.decodeIfPresent([String: Int].self, forKey: .bucketSafariRuleCounts) ?? [:]
        bucketAdvancedRuleCounts = try container.decodeIfPresent([String: Int].self, forKey: .bucketAdvancedRuleCounts) ?? [:]
    }

    func ruleListIdentifier(for bucket: AdBlockBucket) -> String {
        let hash = bucketHashes[bucket.rawValue] ?? "baseline"
        return "com.vellumbrowser.adblock.v\(Self.currentCompilerVersion).\(bucket.rawValue).\(hash)"
    }

    func ruleListIdentifier(forMask mask: AdBlockCategoryMask) -> String {
        let hash = maskHashes[mask.storageKey] ?? "baseline"
        return "com.vellumbrowser.adblock.v\(Self.currentCompilerVersion).\(mask.storageKey).\(hash)"
    }
}
