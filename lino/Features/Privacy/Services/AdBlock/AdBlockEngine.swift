import Combine
import ContentBlockerConverter
import FilterEngine
import Foundation
@preconcurrency import WebKit

final class AdBlockEngine: ObservableObject, @unchecked Sendable {
    static let shared = AdBlockEngine()

    @Published private(set) var isUpdating = false
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var bucketSafariRuleCounts: [AdBlockBucket: Int] = [:]
    @Published private(set) var bucketAdvancedRuleCounts: [AdBlockBucket: Int] = [:]
    @Published private(set) var maskSafariRuleCounts: [String: Int] = [:]
    @Published private(set) var lastUpdateError: String?

    private let storage: AdBlockStorage
    private let updater: AdBlockFilterUpdater
    private let ruleListStore: WKContentRuleListStore
    private let compilationQueue = DispatchQueue(
        label: "com.vellumbrowser.adblock.compile",
        qos: .utility
    )

    private let cacheLock = NSLock()
    private var cachedRuleLists: [String: WKContentRuleList] = [:]
    private var pendingCallbacks: [String: [(WKContentRuleList?) -> Void]] = [:]
    private var cachedWebExtensions: [AdBlockCategoryMask: WebExtension] = [:]
    private var warmingWebExtensionMasks: Set<AdBlockCategoryMask> = []
    private var advancedScriptCache: [String: CachedAdvancedScripts] = [:]
    private var hasScheduledAutoUpdate = false

    private struct CachedAdvancedScripts {
        let scripts: [WKUserScript]
        let fingerprint: String
    }

    init(
        storage: AdBlockStorage = .shared,
        ruleListStore: WKContentRuleListStore = WKContentRuleListStore.default()!
    ) {
        self.storage = storage
        self.updater = AdBlockFilterUpdater(storage: storage)
        self.ruleListStore = ruleListStore

        let metadata = storage.loadMetadata()
        self.lastUpdated = metadata.lastUpdated
        self.bucketSafariRuleCounts = Self.mapCounts(metadata.bucketSafariRuleCounts)
        self.bucketAdvancedRuleCounts = Self.mapCounts(metadata.bucketAdvancedRuleCounts)
        self.maskSafariRuleCounts = metadata.maskSafariRuleCounts
    }

    func prewarm(masks: [AdBlockCategoryMask]? = nil) {
        let metadata = storage.loadMetadata()
        var targetMasks: [AdBlockCategoryMask] = masks ?? []
        if targetMasks.isEmpty {
            // Prewarm masks previously active across the user's Spaces, falling back to default.
            let storedMasks = metadata.maskHashes.keys.compactMap { key -> AdBlockCategoryMask? in
                guard key.hasPrefix("mask-"), let raw = Int(key.dropFirst(5)) else { return nil }
                let mask = AdBlockCategoryMask(rawValue: raw)
                return mask.isEmpty ? nil : mask
            }
            targetMasks = storedMasks.isEmpty ? [.default] : storedMasks
        }

        let uniqueMasks = Array(Set(targetMasks))
        let group = DispatchGroup()
        for mask in uniqueMasks {
            group.enter()
            loadOrCompileMask(mask) { _ in
                group.leave()
            }
        }

        group.notify(queue: DispatchQueue.global(qos: .utility)) { [weak self] in
            guard let self else { return }
            for mask in uniqueMasks {
                _ = self.webExtension(for: mask)
            }
            self.pruneStaleRuleLists(keeping: self.storage.loadMetadata())
        }

        scheduleAutoUpdateIfNeeded()
    }

    func prewarm(for privacySettings: SpacePrivacySettings) {
        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        guard !mask.isEmpty else { return }
        loadOrCompileMask(mask) { [weak self] _ in
            guard let self else { return }
            DispatchQueue.global(qos: .utility).async {
                _ = self.webExtension(for: mask)
            }
        }
    }

    func scheduleAutoUpdateIfNeeded() {
        cacheLock.lock()
        let alreadyScheduled = hasScheduledAutoUpdate
        hasScheduledAutoUpdate = true
        cacheLock.unlock()
        guard !alreadyScheduled else { return }

        Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            await self?.updateFilters(force: false)
        }
    }

    func updateFilters(force: Bool) async {
        let shouldStart: Bool = await MainActor.run {
            if isUpdating { return false }
            isUpdating = true
            lastUpdateError = nil
            return true
        }
        guard shouldStart else { return }

        let outcome = await updater.performUpdate(force: force)

        for bucket in outcome.changedBuckets {
            let identifier = outcome.metadata.ruleListIdentifier(for: bucket)
            if let json = storage.loadCompiledJSON(for: bucket) {
                await compileAndCacheRuleList(identifier: identifier, json: json)
            }
        }

        if !outcome.changedBuckets.isEmpty {
            clearCachedRuleLists()
            storage.clearFilterEngines()
            clearCachedWebExtensions()
            _ = webExtension(for: .default)
            pruneStaleRuleLists(keeping: outcome.metadata)
        }

        await MainActor.run {
            self.lastUpdated = outcome.metadata.lastUpdated
            self.bucketSafariRuleCounts = Self.mapCounts(outcome.metadata.bucketSafariRuleCounts)
            self.bucketAdvancedRuleCounts = Self.mapCounts(outcome.metadata.bucketAdvancedRuleCounts)
            self.lastUpdateError = outcome.errorMessage
            self.isUpdating = false
            if !outcome.changedBuckets.isEmpty {
                NotificationCenter.default.post(name: .adBlockRulesDidUpdate, object: nil)
            }
        }
    }

    func activeRuleCount(for privacySettings: SpacePrivacySettings) -> Int {
        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        let buckets = mask.buckets
        let perBucketSafari = buckets.reduce(0) { $0 + (bucketSafariRuleCounts[$1] ?? 0) }
        let safariCount = maskSafariRuleCounts[mask.storageKey] ?? perBucketSafari
        let advancedCount = buckets.reduce(0) { $0 + (bucketAdvancedRuleCounts[$1] ?? 0) }
        return safariCount + advancedCount
    }

    func cachedRuleListsIfReady(
        for privacySettings: SpacePrivacySettings,
        url: URL?
    ) -> [WKContentRuleList]? {
        guard privacySettings.adBlock.enabled,
              !privacySettings.adBlock.isDomainAllowed(for: url)
        else {
            return []
        }

        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        guard !mask.isEmpty else { return [] }

        let metadata = storage.loadMetadata()
        guard metadata.compilerVersion == AdBlockMetadata.currentCompilerVersion else {
            return nil
        }

        let maskID = metadata.ruleListIdentifier(forMask: mask)
        cacheLock.lock()
        if let combined = cachedRuleLists[maskID] {
            cacheLock.unlock()
            return [combined]
        }

        let buckets = mask.buckets
        var resolved: [WKContentRuleList] = []
        resolved.reserveCapacity(buckets.count)
        for bucket in buckets {
            let identifier = metadata.ruleListIdentifier(for: bucket)
            guard let list = cachedRuleLists[identifier] else {
                cacheLock.unlock()
                return nil
            }
            resolved.append(list)
        }
        cacheLock.unlock()
        return resolved
    }

    func ruleLists(
        for privacySettings: SpacePrivacySettings,
        url: URL?,
        completion: @escaping ([WKContentRuleList]) -> Void
    ) {
        if let fast = cachedRuleListsIfReady(for: privacySettings, url: url) {
            completion(fast)
            return
        }

        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        guard !mask.isEmpty else {
            completion([])
            return
        }

        // Fast path: compile and attach 1 single merged WKContentRuleList per active category mask
        // so WebKit runs 1 DFA traversal instead of up to 4 per subresource load.
        loadOrCompileMask(mask) { [weak self] combinedList in
            if let combinedList {
                completion([combinedList])
                return
            }
            guard let self else {
                completion([])
                return
            }
            let buckets = mask.buckets
            let group = DispatchGroup()
            let resultLock = NSLock()
            var orderedResults = [WKContentRuleList?](repeating: nil, count: buckets.count)

            for (idx, bucket) in buckets.enumerated() {
                group.enter()
                self.loadOrCompileBucket(bucket) { ruleList in
                    resultLock.lock()
                    orderedResults[idx] = ruleList
                    resultLock.unlock()
                    group.leave()
                }
            }

            group.notify(queue: .main) {
                completion(orderedResults.compactMap { $0 })
            }
        }
    }

    func makeAdvancedUserScript(
        for url: URL,
        privacySettings: SpacePrivacySettings
    ) -> WKUserScript? {
        makeAdvancedUserScripts(for: url, privacySettings: privacySettings)?.scripts.first
    }

    /// Non-blocking lookup of compiled advanced scripts (CSS, scriptlets, and main-frame-only extended CSS).
    /// Returns `nil` immediately if the URL has no matching advanced rules or while the FilterEngine warms up
    /// asynchronously off the main thread.
    func makeAdvancedUserScripts(
        for url: URL,
        privacySettings: SpacePrivacySettings
    ) -> (scripts: [WKUserScript], fingerprint: String)? {
        guard privacySettings.adBlock.enabled,
              !privacySettings.adBlock.isDomainAllowed(for: url),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty
        else {
            return nil
        }

        let mask = AdBlockCategoryMask(privacySettings: privacySettings)
        guard !mask.isEmpty else { return nil }

        let cacheKey = "\(mask.rawValue)|\(host)"
        cacheLock.lock()
        if let cached = advancedScriptCache[cacheKey] {
            cacheLock.unlock()
            return cached.scripts.isEmpty ? nil : (cached.scripts, cached.fingerprint)
        }
        cacheLock.unlock()

        guard let webExt = cachedWebExtensionIfReady(for: mask) else {
            return nil
        }
        guard let config = webExt.lookup(pageUrl: url, topUrl: nil) else {
            storeAdvancedScriptCache(key: cacheKey, value: CachedAdvancedScripts(scripts: [], fingerprint: ""))
            return nil
        }

        let built = AdBlockScriptletRuntime.shared.buildUserScripts(for: config, pageURL: url)
        let entry = CachedAdvancedScripts(
            scripts: built?.scripts ?? [],
            fingerprint: built?.fingerprint ?? ""
        )
        storeAdvancedScriptCache(key: cacheKey, value: entry)
        return entry.scripts.isEmpty ? nil : (entry.scripts, entry.fingerprint)
    }

    private func storeAdvancedScriptCache(key: String, value: CachedAdvancedScripts) {
        cacheLock.lock()
        if advancedScriptCache.count >= 256 {
            advancedScriptCache.removeAll()
        }
        advancedScriptCache[key] = value
        cacheLock.unlock()
    }

    // MARK: - Private Helpers

    private func loadOrCompileMask(
        _ mask: AdBlockCategoryMask,
        completion: @escaping (WKContentRuleList?) -> Void
    ) {
        let metadata = storage.loadMetadata()
        let isCurrentSchema = metadata.compilerVersion == AdBlockMetadata.currentCompilerVersion
        let identifier = metadata.ruleListIdentifier(forMask: mask)

        cacheLock.lock()
        if isCurrentSchema, let cached = cachedRuleLists[identifier] {
            cacheLock.unlock()
            completion(cached)
            return
        }
        if pendingCallbacks[identifier] != nil {
            pendingCallbacks[identifier, default: []].append(completion)
            cacheLock.unlock()
            return
        }
        pendingCallbacks[identifier] = [completion]
        cacheLock.unlock()

        let compileFromSource = { [weak self] in
            guard let self else { return }
            self.compilationQueue.async {
                guard let (json, updatedMeta) = self.updater.ensureCombinedMaskCompiledIfNeeded(mask) else {
                    self.finishLoadingRuleList(identifier: identifier, ruleList: nil)
                    return
                }

                let targetIdentifier = updatedMeta.ruleListIdentifier(forMask: mask)
                DispatchQueue.main.async {
                    self.publishMetadataCounts(updatedMeta)
                    self.ruleListStore.compileContentRuleList(
                        forIdentifier: targetIdentifier,
                        encodedContentRuleList: json
                    ) { [weak self] compiled, error in
                        if let error {
                            print("Failed to compile combined AdBlock mask \(mask.storageKey): \(error.localizedDescription)")
                        }
                        self?.finishLoadingRuleList(
                            identifier: identifier,
                            alternateIdentifier: targetIdentifier,
                            ruleList: compiled
                        )
                    }
                }
            }
        }

        guard isCurrentSchema, metadata.maskHashes[mask.storageKey] != nil else {
            compileFromSource()
            return
        }

        let performLookup = { [weak self] in
            guard let self else { return }
            self.ruleListStore.lookUpContentRuleList(forIdentifier: identifier) { [weak self] existingList, _ in
                guard let self else { return }
                if let existingList {
                    self.finishLoadingRuleList(identifier: identifier, ruleList: existingList)
                    return
                }
                compileFromSource()
            }
        }

        if Thread.isMainThread {
            performLookup()
        } else {
            DispatchQueue.main.async(execute: performLookup)
        }
    }

    private func loadOrCompileBucket(
        _ bucket: AdBlockBucket,
        completion: @escaping (WKContentRuleList?) -> Void
    ) {
        let metadata = storage.loadMetadata()
        let isCurrentSchema = metadata.compilerVersion == AdBlockMetadata.currentCompilerVersion
        let identifier = metadata.ruleListIdentifier(for: bucket)

        cacheLock.lock()
        if isCurrentSchema, let cached = cachedRuleLists[identifier] {
            cacheLock.unlock()
            completion(cached)
            return
        }
        if pendingCallbacks[identifier] != nil {
            pendingCallbacks[identifier, default: []].append(completion)
            cacheLock.unlock()
            return
        }
        pendingCallbacks[identifier] = [completion]
        cacheLock.unlock()

        let compileFromSource = { [weak self] in
            guard let self else { return }
            self.compilationQueue.async {
                guard let (json, updatedMeta) = self.updater.ensureBucketCompiledIfNeeded(bucket) else {
                    self.finishLoadingRuleList(identifier: identifier, ruleList: nil)
                    return
                }

                let targetIdentifier = updatedMeta.ruleListIdentifier(for: bucket)
                DispatchQueue.main.async {
                    self.publishMetadataCounts(updatedMeta)
                    self.ruleListStore.compileContentRuleList(
                        forIdentifier: targetIdentifier,
                        encodedContentRuleList: json
                    ) { [weak self] compiled, error in
                        if let error {
                            print("Failed to compile AdBlock bucket \(bucket.rawValue): \(error.localizedDescription)")
                        }
                        self?.finishLoadingRuleList(
                            identifier: identifier,
                            alternateIdentifier: targetIdentifier,
                            ruleList: compiled
                        )
                    }
                }
            }
        }

        guard isCurrentSchema else {
            compileFromSource()
            return
        }

        let performLookup = { [weak self] in
            guard let self else { return }
            self.ruleListStore.lookUpContentRuleList(forIdentifier: identifier) { [weak self] existingList, _ in
                guard let self else { return }
                if let existingList {
                    self.finishLoadingRuleList(identifier: identifier, ruleList: existingList)
                    return
                }
                compileFromSource()
            }
        }
        if Thread.isMainThread {
            performLookup()
        } else {
            DispatchQueue.main.async(execute: performLookup)
        }
    }

    private func finishLoadingRuleList(
        identifier: String,
        alternateIdentifier: String? = nil,
        ruleList: WKContentRuleList?
    ) {
        cacheLock.lock()
        if let ruleList {
            cachedRuleLists[identifier] = ruleList
            if let alternateIdentifier {
                cachedRuleLists[alternateIdentifier] = ruleList
            }
        }
        let callbacks = pendingCallbacks.removeValue(forKey: identifier) ?? []
        cacheLock.unlock()

        callbacks.forEach { $0(ruleList) }
    }

    private func compileAndCacheRuleList(identifier: String, json: String) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                self.ruleListStore.compileContentRuleList(
                    forIdentifier: identifier,
                    encodedContentRuleList: json
                ) { [weak self] compiled, error in
                    if let error {
                        print("Failed to compile updated AdBlock list \(identifier): \(error.localizedDescription)")
                    }
                    if let self, let compiled {
                        self.cacheLock.lock()
                        self.cachedRuleLists[identifier] = compiled
                        self.cacheLock.unlock()
                    }
                    continuation.resume()
                }
            }
        }
    }

    private func clearCachedRuleLists() {
        cacheLock.lock()
        cachedRuleLists.removeAll()
        cacheLock.unlock()
    }

    private func clearCachedWebExtensions() {
        cacheLock.lock()
        cachedWebExtensions.removeAll()
        advancedScriptCache.removeAll()
        cacheLock.unlock()
    }

    private func cachedWebExtensionIfReady(for mask: AdBlockCategoryMask) -> WebExtension? {
        cacheLock.lock()
        if let cached = cachedWebExtensions[mask] {
            cacheLock.unlock()
            return cached
        }
        let shouldWarm = warmingWebExtensionMasks.insert(mask).inserted
        cacheLock.unlock()

        if shouldWarm {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self else { return }
                _ = self.webExtension(for: mask)
                self.cacheLock.lock()
                self.warmingWebExtensionMasks.remove(mask)
                self.cacheLock.unlock()
            }
        }
        return nil
    }

    private func webExtension(for mask: AdBlockCategoryMask) -> WebExtension? {
        cacheLock.lock()
        if let cached = cachedWebExtensions[mask] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let containerURL = storage.engineContainerURL(for: mask)
        guard let webExt = try? WebExtension(
            containerURL: containerURL,
            version: SafariVersion.autodetect()
        ) else {
            return nil
        }

        // If binary FilterEngine index isn't built yet, build it from bucket advanced rules.
        let probeURL = URL(string: "https://example.com")!
        if webExt.lookup(pageUrl: probeURL, topUrl: nil) == nil {
            var mergedAdvanced: [String] = []
            for bucket in mask.buckets {
                _ = updater.ensureBucketCompiledIfNeeded(bucket)
                if let adv = storage.loadCompiledAdvancedRules(for: bucket), !adv.isEmpty {
                    mergedAdvanced.append(adv)
                }
            }
            let combinedText = mergedAdvanced.joined(separator: "\n")
            _ = try? webExt.buildFilterEngine(rules: combinedText)
        }

        cacheLock.lock()
        cachedWebExtensions[mask] = webExt
        cacheLock.unlock()
        return webExt
    }

    func pruneStaleRuleLists(keeping metadata: AdBlockMetadata, completion: (() -> Void)? = nil) {
        var validIDs = Set(AdBlockBucket.allCases.map { metadata.ruleListIdentifier(for: $0) })
        for (storageKey, hash) in metadata.maskHashes {
            validIDs.insert("com.vellumbrowser.adblock.v\(AdBlockMetadata.currentCompilerVersion).\(storageKey).\(hash)")
        }
        let store = ruleListStore
        DispatchQueue.main.async {
            store.getAvailableContentRuleListIdentifiers { identifiers in
                let stale = (identifiers ?? []).filter {
                    $0.hasPrefix("com.vellumbrowser.adblock.") && !validIDs.contains($0)
                }
                guard !stale.isEmpty else {
                    completion?()
                    return
                }
                let group = DispatchGroup()
                for id in stale {
                    group.enter()
                    store.removeContentRuleList(forIdentifier: id) { _ in
                        group.leave()
                    }
                }
                group.notify(queue: .main) {
                    completion?()
                }
            }
        }
    }

    private func publishMetadataCounts(_ metadata: AdBlockMetadata) {
        let safariCounts = Self.mapCounts(metadata.bucketSafariRuleCounts)
        let advCounts = Self.mapCounts(metadata.bucketAdvancedRuleCounts)
        let maskCounts = metadata.maskSafariRuleCounts
        DispatchQueue.main.async {
            if let lastUpdated = metadata.lastUpdated {
                self.lastUpdated = lastUpdated
            }
            self.bucketSafariRuleCounts = safariCounts
            self.bucketAdvancedRuleCounts = advCounts
            self.maskSafariRuleCounts = maskCounts
        }
    }

    private static func mapCounts(_ raw: [String: Int]) -> [AdBlockBucket: Int] {
        var mapped: [AdBlockBucket: Int] = [:]
        for (key, value) in raw {
            if let bucket = AdBlockBucket(rawValue: key) {
                mapped[bucket] = value
            }
        }
        return mapped
    }
}
