import ContentBlockerConverter
import Foundation

struct AdBlockUpdateOutcome {
    let changedBuckets: Set<AdBlockBucket>
    let metadata: AdBlockMetadata
    let didCheckRemote: Bool
    let errorMessage: String?
}

final class AdBlockFilterUpdater {
    private let storage: AdBlockStorage
    private let session: URLSession

    init(storage: AdBlockStorage = .shared) {
        self.storage = storage
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    func performUpdate(force: Bool) async -> AdBlockUpdateOutcome {
        var metadata = storage.loadMetadata()
        let now = Date()

        if !force,
           let lastAttempt = metadata.lastAttemptedUpdate,
           now.timeIntervalSince(lastAttempt) < 24 * 60 * 60
        {
            return AdBlockUpdateOutcome(
                changedBuckets: [],
                metadata: metadata,
                didCheckRemote: false,
                errorMessage: nil
            )
        }

        metadata.lastAttemptedUpdate = now

        var changedBuckets: Set<AdBlockBucket> = []
        var firstError: String?

        for bucket in AdBlockBucket.allCases {
            var bucketSourceChanged = false

            for source in bucket.sources {
                do {
                    let result = try await fetchIfModified(
                        source: source,
                        etag: metadata.etags[source.id],
                        lastModified: metadata.lastModified[source.id]
                    )
                    if let newETag = result.etag {
                        metadata.etags[source.id] = newETag
                    }
                    if let newLastModified = result.lastModified {
                        metadata.lastModified[source.id] = newLastModified
                    }
                    if let text = result.body {
                        try storage.saveSourceText(text, for: source.id)
                        bucketSourceChanged = true
                    }
                } catch {
                    if firstError == nil {
                        firstError = error.localizedDescription
                    }
                }
            }

            let needsSchemaRecompile = metadata.compilerVersion != AdBlockMetadata.currentCompilerVersion
            if bucketSourceChanged || needsSchemaRecompile || storage.loadCompiledJSON(for: bucket) == nil {
                if let compiled = convertBucket(bucket) {
                    let optimized = Self.optimizeSafariRulesJSON(compiled.safariRulesJSON)
                    let sanitizedAdvanced = Self.sanitizeAdvancedRules(compiled.advancedRulesText)
                    do {
                        try storage.saveCompiledOutput(
                            safariJSON: optimized.json,
                            advancedRules: sanitizedAdvanced,
                            for: bucket
                        )
                        let newHash = AdBlockStorage.shortHash(of: optimized.json)
                        if metadata.bucketHashes[bucket.rawValue] != newHash || needsSchemaRecompile {
                            changedBuckets.insert(bucket)
                        }
                        metadata.bucketHashes[bucket.rawValue] = newHash
                        metadata.bucketSafariRuleCounts[bucket.rawValue] = optimized.ruleCount
                        metadata.bucketAdvancedRuleCounts[bucket.rawValue] = Self.countNonEmptyLines(in: sanitizedAdvanced)
                    } catch {
                        if firstError == nil {
                            firstError = error.localizedDescription
                        }
                    }
                }
            }
        }

        if !changedBuckets.isEmpty || metadata.compilerVersion != AdBlockMetadata.currentCompilerVersion {
            storage.clearCompiledMasks()
            metadata.maskHashes.removeAll()
        }

        metadata.compilerVersion = AdBlockMetadata.currentCompilerVersion
        if firstError == nil || !changedBuckets.isEmpty {
            metadata.lastUpdated = now
        }
        storage.saveMetadata(metadata)

        return AdBlockUpdateOutcome(
            changedBuckets: changedBuckets,
            metadata: metadata,
            didCheckRemote: true,
            errorMessage: firstError
        )
    }

    func ensureBucketCompiledIfNeeded(_ bucket: AdBlockBucket) -> (json: String, metadata: AdBlockMetadata)? {
        let initialMeta = storage.loadMetadata()
        let isCurrentSchema = initialMeta.compilerVersion == AdBlockMetadata.currentCompilerVersion
        if isCurrentSchema,
           let existingJSON = storage.loadCompiledJSON(for: bucket),
           initialMeta.bucketHashes[bucket.rawValue] != nil
        {
            return (existingJSON, initialMeta)
        }

        if !isCurrentSchema {
            var didUpgradeSchema = false
            storage.updateMetadata { current in
                if current.compilerVersion != AdBlockMetadata.currentCompilerVersion {
                    current.bucketHashes.removeAll()
                    current.maskHashes.removeAll()
                    current.compilerVersion = AdBlockMetadata.currentCompilerVersion
                    didUpgradeSchema = true
                }
            }
            if didUpgradeSchema {
                storage.clearFilterEngines()
                storage.clearCompiledMasks()
            }
        }

        guard let compiled = convertBucket(bucket) else {
            return nil
        }

        let optimized = Self.optimizeSafariRulesJSON(compiled.safariRulesJSON)
        let sanitizedAdvanced = Self.sanitizeAdvancedRules(compiled.advancedRulesText)
        do {
            try storage.saveCompiledOutput(
                safariJSON: optimized.json,
                advancedRules: sanitizedAdvanced,
                for: bucket
            )
            let hash = AdBlockStorage.shortHash(of: optimized.json)
            let advCount = Self.countNonEmptyLines(in: sanitizedAdvanced)
            let updatedMeta = storage.updateMetadata { current in
                current.compilerVersion = AdBlockMetadata.currentCompilerVersion
                current.bucketHashes[bucket.rawValue] = hash
                current.bucketSafariRuleCounts[bucket.rawValue] = optimized.ruleCount
                current.bucketAdvancedRuleCounts[bucket.rawValue] = advCount
                if current.lastUpdated == nil {
                    current.lastUpdated = Date()
                }
            }
            return (optimized.json, updatedMeta)
        } catch {
            return nil
        }
    }

    /// Compiles all buckets in `mask` into a single deduplicated, WebKit-optimized Safari Content Blocker JSON
    /// so WebKit traverses 1 DFA instead of up to 4 separate DFAs on every resource load.
    /// Returns `nil` if the combined rule count exceeds WebKit's 150,000-rule limit so callers can fall back per bucket.
    func ensureCombinedMaskCompiledIfNeeded(_ mask: AdBlockCategoryMask) -> (json: String, metadata: AdBlockMetadata)? {
        let buckets = mask.buckets
        guard !buckets.isEmpty else { return nil }

        let initialMeta = storage.loadMetadata()
        let isCurrentSchema = initialMeta.compilerVersion == AdBlockMetadata.currentCompilerVersion
        if isCurrentSchema,
           let existingJSON = storage.loadCompiledMaskJSON(for: mask),
           initialMeta.maskHashes[mask.storageKey] != nil
        {
            return (existingJSON, initialMeta)
        }

        if !isCurrentSchema {
            var didUpgradeSchema = false
            storage.updateMetadata { current in
                if current.compilerVersion != AdBlockMetadata.currentCompilerVersion {
                    current.bucketHashes.removeAll()
                    current.maskHashes.removeAll()
                    current.compilerVersion = AdBlockMetadata.currentCompilerVersion
                    didUpgradeSchema = true
                }
            }
            if didUpgradeSchema {
                storage.clearFilterEngines()
                storage.clearCompiledMasks()
            }
        }

        guard let compiled = convertBuckets(buckets) else {
            return nil
        }

        let optimized = Self.optimizeSafariRulesJSON(compiled.safariRulesJSON)
        // Stay safely below WebKit's 150,000-rule ceiling per WKContentRuleList.
        guard optimized.ruleCount <= 145_000 else {
            return nil
        }

        do {
            try storage.saveCompiledMaskJSON(optimized.json, for: mask)
            let hash = AdBlockStorage.shortHash(of: optimized.json)
            let updatedMeta = storage.updateMetadata { current in
                current.compilerVersion = AdBlockMetadata.currentCompilerVersion
                current.maskHashes[mask.storageKey] = hash
                current.maskSafariRuleCounts[mask.storageKey] = optimized.ruleCount
                if current.lastUpdated == nil {
                    current.lastUpdated = Date()
                }
            }
            return (optimized.json, updatedMeta)
        } catch {
            return nil
        }
    }

    func convertBucket(_ bucket: AdBlockBucket) -> ConversionResult? {
        convertBuckets([bucket])
    }

    func convertBuckets(_ buckets: [AdBlockBucket]) -> ConversionResult? {
        var combinedLines: [String] = []
        var seen: Set<String> = []
        for bucket in buckets {
            for source in bucket.sources {
                guard let text = storage.loadSourceText(for: source.id) else { continue }
                let pruneCNAMEBloat = (bucket == .privacy)
                text.enumerateLines { rawLine, _ in
                    let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !trimmed.hasPrefix("!") else { return }
                    if pruneCNAMEBloat, Self.isBareSubdomainCNAMETrackerRule(trimmed) {
                        return
                    }
                    if seen.insert(trimmed).inserted {
                        combinedLines.append(trimmed)
                    }
                }
            }
        }
        guard !combinedLines.isEmpty else { return nil }

        return ContentBlockerConverter().convertArray(
            rules: combinedLines,
            safariVersion: SafariVersion.autodetect(),
            advancedBlocking: true,
            maxJsonSizeBytes: nil,
            progress: nil
        )
    }

    /// Post-processes Safari Content Blocker JSON to eliminate WebKit per-subresource and `StyleResolver` bottlenecks
    /// while preserving full ad/tracker blocking semantics:
    /// 1. Restricts every `css-display-none` rule without `resource-type` to `["document"]` so ~19k `.*` CSS rules
    ///    never evaluate against image/font/script/XHR subresources.
    /// 2. Restricts pre-block `ignore-previous-rules` (`$elemhide` exceptions) to `["document"]`.
    /// 3. Coalesces contiguous `.*` + `if-domain`-only `ignore-previous-rules` entries into one rule.
    /// 4. Prunes unbucketable global CSS selectors (`[style*=]`, `[class*=]`, combinators) from unscoped global rules
    ///    while preserving 100% of domain-scoped `if-domain` CSS and O(1) `#id` / `.class` global selectors.
    static func optimizeSafariRulesJSON(_ rawJSON: String) -> (json: String, ruleCount: Int) {
        guard let data = rawJSON.data(using: .utf8),
              let rules = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            return (rawJSON, 0)
        }

        var seenNonCSSAction = false
        var optimized: [[String: Any]] = []
        optimized.reserveCapacity(rules.count)

        for var rule in rules {
            guard var action = rule["action"] as? [String: Any],
                  let actionType = action["type"] as? String,
                  var trigger = rule["trigger"] as? [String: Any]
            else {
                continue
            }

            if actionType == "css-display-none" {
                if trigger["if-domain"] == nil, let selector = action["selector"] as? String {
                    let filtered = filterSimpleGlobalCSSSelectors(selector)
                    if filtered.isEmpty {
                        continue
                    }
                    action["selector"] = filtered
                    rule["action"] = action
                }
                // Keep rules as separate hashed entries. Merging into multi-KB selector strings
                // made main-document StyleResolver slower (NewsSite/Speedometer regression).
                if (trigger["url-filter"] as? String) == ".*" {
                    trigger["url-filter"] = "^https?://"
                }
                if trigger["if-domain"] == nil, trigger["load-context"] == nil {
                    trigger["load-context"] = ["top-frame"]
                }
                if trigger["resource-type"] == nil {
                    trigger["resource-type"] = ["document"]
                }
                rule["trigger"] = trigger
                optimized.append(rule)
                continue
            }

            if actionType == "ignore-previous-rules" && !seenNonCSSAction {
                if trigger["resource-type"] == nil {
                    trigger["resource-type"] = ["document"]
                    rule["trigger"] = trigger
                }
            } else if actionType != "ignore-previous-rules" {
                seenNonCSSAction = true
            }

            if actionType == "ignore-previous-rules",
               (trigger["url-filter"] as? String) == ".*",
               let newDomains = trigger["if-domain"] as? [String],
               isPlainDomainOnlyTrigger(trigger),
               var prev = optimized.last,
               (prev["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules",
               var prevTrigger = prev["trigger"] as? [String: Any],
               (prevTrigger["url-filter"] as? String) == ".*",
               var prevDomains = prevTrigger["if-domain"] as? [String],
               isPlainDomainOnlyTrigger(prevTrigger),
               (prevTrigger["resource-type"] as? [String]) == (trigger["resource-type"] as? [String])
            {
                prevDomains.append(contentsOf: newDomains)
                prevTrigger["if-domain"] = prevDomains
                prev["trigger"] = prevTrigger
                optimized[optimized.count - 1] = prev
                continue
            }

            optimized.append(rule)
        }

        guard let encodedData = try? JSONSerialization.data(
            withJSONObject: optimized,
            options: [.withoutEscapingSlashes]
        ),
            let encoded = String(data: encodedData, encoding: .utf8)
        else {
            return (rawJSON, rules.count)
        }
        return (encoded, optimized.count)
    }

    private static func isPlainDomainOnlyTrigger(_ trigger: [String: Any]) -> Bool {
        trigger["unless-domain"] == nil
            && trigger["load-type"] == nil
            && trigger["load-context"] == nil
            && trigger["if-top-url"] == nil
            && trigger["unless-top-url"] == nil
            && trigger["if-frame-url"] == nil
    }

    private static func filterSimpleGlobalCSSSelectors(_ selector: String) -> String {
        var kept: [String] = []
        for rawPart in selector.split(separator: ",") {
            let trimmed = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            if isSimpleIDOrClassSelector(trimmed) {
                kept.append(trimmed)
            }
        }
        return kept.joined(separator: ", ")
    }

    /// Matches pure O(1)-bucketed `#id` or `.class` selectors that WebKit indexes directly in `RuleSet` hash tables.
    static func isSimpleIDOrClassSelector(_ selector: String) -> Bool {
        guard selector.count >= 2,
              let first = selector.first,
              first == "#" || first == "."
        else {
            return false
        }
        for scalar in selector.unicodeScalars.dropFirst() {
            let v = scalar.value
            let isAlphaNum = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
            if !(isAlphaNum || v == 0x2D || v == 0x5F) { // '-' or '_'
                return false
            }
        }
        return true
    }

    /// Identifies auto-generated merchant CNAME-cloaking single-site subdomain rules like `||sst.shop.com^`
    /// (optionally with simple `$third-party` / `$script` / … suffixes) that bloat WebKit's compiled DFA.
    static func isBareSubdomainCNAMETrackerRule(_ line: String) -> Bool {
        guard line.hasPrefix("||") else { return false }
        var body = String(line.dropFirst(2))
        if let dollar = body.firstIndex(of: "$") {
            let options = body[body.index(after: dollar)...]
            // Only strip simple resource/context options; keep complex / path / exception rules.
            let allowed: Set<Substring> = [
                "third-party", "script", "image", "xmlhttprequest", "ping", "subdocument", "font", "media", "websocket"
            ]
            let parts = options.split(separator: ",")
            guard !parts.isEmpty, parts.allSatisfy({ allowed.contains($0) }) else { return false }
            body = String(body[..<dollar])
        }
        guard body.hasSuffix("^") else { return false }
        body.removeLast()
        guard !body.isEmpty else { return false }

        var dotCount = 0
        var lastDotIndex: String.Index?
        var secondLastDotIndex: String.Index?

        for idx in body.indices {
            let ch = body[idx]
            if ch == "." {
                dotCount += 1
                secondLastDotIndex = lastDotIndex
                lastDotIndex = idx
            } else if !((ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "-") {
                return false
            }
        }

        guard dotCount >= 2 else { return false }
        if dotCount == 2, let sldStart = secondLastDotIndex, let tldStart = lastDotIndex {
            let sld = body[body.index(after: sldStart)..<tldStart]
            if sld == "co" || sld == "com" || sld == "org" || sld == "net" || sld == "gov" || sld == "edu" || sld == "ac" {
                return false
            }
        }
        return true
    }

    /// Strips unscoped (generic) advanced rules that have no domain restriction and would otherwise tax
    /// every page / iframe:
    /// - `#?#` / `#$?#` → force `extended-css.min.js` + document-wide MutationObserver
    /// - `#%#` → inject AdGuard scriptlets + head MutationObserver on every document
    /// - `#$#` → inject global CSS (often pathological attribute substring selectors) into every document
    static func sanitizeAdvancedRules(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var kept: [String] = []
        raw.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            // Unscoped advanced markers always start at column 0 with `#`. Domain-scoped forms are
            // `example.com#?#...` / `example.com#%#...` / `example.com#$#...`.
            if trimmed.hasPrefix("#?#")
                || trimmed.hasPrefix("#$?#")
                || trimmed.hasPrefix("#%#")
                || trimmed.hasPrefix("#$#")
            {
                return
            }
            kept.append(trimmed)
        }
        return kept.isEmpty ? nil : kept.joined(separator: "\n")
    }

    private static func countNonEmptyLines(in text: String?) -> Int {
        guard let text, !text.isEmpty else { return 0 }
        var count = 0
        text.enumerateLines { line, _ in
            if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                count += 1
            }
        }
        return count
    }

    private struct FetchResult {
        let body: String?
        let etag: String?
        let lastModified: String?
    }

    private func fetchIfModified(
        source: AdBlockFilterSource,
        etag: String?,
        lastModified: String?
    ) async throws -> FetchResult {
        var request = URLRequest(url: source.url)
        request.setValue("LinoBrowser/1.0", forHTTPHeaderField: "User-Agent")
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified, !lastModified.isEmpty {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        let respETag = http.value(forHTTPHeaderField: "ETag")
        let respLastModified = http.value(forHTTPHeaderField: "Last-Modified")

        if http.statusCode == 304 {
            return FetchResult(body: nil, etag: respETag ?? etag, lastModified: respLastModified ?? lastModified)
        }

        guard (200 ... 299).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty
        else {
            throw URLError(.badServerResponse)
        }

        return FetchResult(body: text, etag: respETag, lastModified: respLastModified)
    }
}
