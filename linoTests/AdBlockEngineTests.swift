import ContentBlockerConverter
import FilterEngine
import Foundation
@testable import Lino
import WebKit
import XCTest

final class AdBlockEngineTests: XCTestCase {
    func testSpaceAdBlockSettingsBackwardCompatibleDecodingAndDefaults() throws {
        let legacyJSON = #"{"enabled": true}"#
        let decoded = try JSONDecoder().decode(
            SpaceAdBlockSettings.self,
            from: Data(legacyJSON.utf8)
        )
        XCTAssertTrue(decoded.enabled)
        XCTAssertTrue(decoded.blockRegional)
        XCTAssertFalse(decoded.blockAnnoyances)
        XCTAssertTrue(decoded.allowedDomains.isEmpty)

        let privacyDefaults = SpacePrivacySettings()
        XCTAssertTrue(privacyDefaults.adBlock.enabled)
        XCTAssertTrue(privacyDefaults.blockThirdPartyTrackers)
        XCTAssertFalse(privacyDefaults.blockFingerprinting)
    }

    func testDomainAllowlistNormalizationAndSubdomainMatching() {
        var adBlock = SpaceAdBlockSettings()
        adBlock.setDomainAllowed(true, host: "https://WWW.Example.COM/path?q=1")
        XCTAssertEqual(adBlock.allowedDomains, ["example.com"])

        XCTAssertTrue(adBlock.isDomainAllowed(for: URL(string: "https://example.com/")))
        XCTAssertTrue(adBlock.isDomainAllowed(for: URL(string: "https://sub.example.com/page")))
        XCTAssertFalse(adBlock.isDomainAllowed(for: URL(string: "https://notexample.com/")))

        adBlock.setDomainAllowed(false, host: "sub.example.com")
        XCTAssertTrue(adBlock.allowedDomains.isEmpty)
    }

    func testContentBlockerConverterAndWebKitCompilation() throws {
        let rules = [
            "||doubleclick.net^",
            "||googlesyndication.com^$third-party",
            "@@||ads.example.com^$document",
            "example.org##.ad-banner",
            "example.org#%#//scriptlet('set-constant', 'adblockTest', 'true')"
        ]

        let result = ContentBlockerConverter().convertArray(
            rules: rules,
            safariVersion: SafariVersion.autodetect(),
            advancedBlocking: true
        )

        XCTAssertGreaterThan(result.safariRulesCount, 0)
        XCTAssertNotNil(result.advancedRulesText)
        XCTAssertTrue(result.advancedRulesText?.contains("set-constant") == true)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-ab-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = try XCTUnwrap(WKContentRuleListStore(url: tmpDir))
        let exp = expectation(description: "Compile WebKit content rule list")
        var compiledList: WKContentRuleList?
        var compileError: Error?

        DispatchQueue.main.async {
            store.compileContentRuleList(
                forIdentifier: "test-bucket",
                encodedContentRuleList: result.safariRulesJSON
            ) { list, error in
                compiledList = list
                compileError = error
                exp.fulfill()
            }
        }

        wait(for: [exp], timeout: 10)
        XCTAssertNil(compileError)
        XCTAssertNotNil(compiledList)
    }

    func testFilterEngineLookupAndScriptletRuntime() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-fe-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let advancedRules = """
        example.com##.sponsored-card
        example.com#?#div:contains(Sponsored)
        example.com#%#//scriptlet('set-constant', 'ytAdBlocked', 'true')
        """

        let webExt = try WebExtension(containerURL: tmpDir, version: SafariVersion.autodetect())
        _ = try webExt.buildFilterEngine(rules: advancedRules)

        let matchedURL = try XCTUnwrap(URL(string: "https://www.example.com/watch"))
        let matchedConfig = try XCTUnwrap(webExt.lookup(pageUrl: matchedURL, topUrl: nil))
        XCTAssertFalse(matchedConfig.css.isEmpty)
        XCTAssertFalse(matchedConfig.extendedCss.isEmpty)
        XCTAssertEqual(matchedConfig.scriptlets.first?.name, "set-constant")

        let scriptSource = AdBlockScriptletRuntime.shared.buildScriptSource(
            for: matchedConfig,
            pageURL: matchedURL
        )
        XCTAssertNotNil(scriptSource)
        XCTAssertTrue(scriptSource?.contains("__lino-ab-css") == true, "Missing CSS injection in: \(scriptSource ?? "nil")")
        XCTAssertTrue(scriptSource?.contains("ExtendedCss") == true, "Missing ExtendedCss in: \(scriptSource ?? "nil")")

        let cleanURL = try XCTUnwrap(URL(string: "https://unrelated.org/"))
        let cleanConfig = webExt.lookup(pageUrl: cleanURL, topUrl: nil)
        if let cleanConfig {
            XCTAssertNil(
                AdBlockScriptletRuntime.shared.buildScriptSource(for: cleanConfig, pageURL: cleanURL)
            )
        }
    }

    func testBundledBaselineResourcesLoadAndDecompress() {
        for sourceId in ["2_optimized", "204_optimized", "3_optimized", "118_optimized", "224_optimized", "14_optimized"] {
            let text = AdBlockStorage.shared.loadSourceText(for: sourceId)
            XCTAssertNotNil(text, "Missing bundled baseline filter: \(sourceId)")
            XCTAssertFalse(text?.isEmpty ?? true)
        }
        XCTAssertNotNil(AdBlockScriptletRuntime.shared.lookupScriptlet(named: "set-constant"))
        XCTAssertNotNil(AdBlockScriptletRuntime.shared.lookupScriptlet(named: "ubo-set-constant.js"))
    }

    func testCNAMEBloatFilterAndUnscopedExtendedCSSSanitization() {
        // Prunes bare 3+-label merchant CNAME-cloaking rules
        XCTAssertTrue(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||sst.randomshop.com^"))
        XCTAssertTrue(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||load.example-store.de^"))
        XCTAssertTrue(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||a.b.example.co.uk^"))

        // Preserves 2-label domains, 2-level ccTLD domains, optioned rules, path rules, and exceptions
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||doubleclick.net^"))
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||tracker.co.uk^"))
        // Simple $third-party / $script merchant CNAME rows are also pruned (DFA bloat).
        XCTAssertTrue(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||sst.randomshop.com^$third-party"))
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||doubleclick.net^$third-party"))
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||analytics.google.com/g/collect"))
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("@@||sst.randomshop.com^"))

        // Strips unscoped extended-CSS / scriptlets / CSS-inject while preserving domain-scoped rules
        let raw = """
        #?##adbd.overdiv
        #$?#html > div[style="position: fixed;"] { remove: true; }
        #%#//scriptlet('set-constant', 'globalAd', 'true')
        #$#div[class*=" "][style^="width: 1px"] { display: block !important; }
        example.com#?#div:contains(Sponsored)
        example.com##.ad-slot
        example.com#%#//scriptlet('set-constant', 'x', '1')
        example.com#$#.ad { display: none !important; }
        """
        let sanitized = AdBlockFilterUpdater.sanitizeAdvancedRules(raw) ?? ""
        XCTAssertFalse(sanitized.contains("#?##adbd.overdiv"))
        XCTAssertFalse(sanitized.contains("#$?#html"))
        XCTAssertFalse(sanitized.contains("globalAd"))
        XCTAssertFalse(sanitized.contains(#"[class*=" "]"#))
        XCTAssertTrue(sanitized.contains("example.com#?#div:contains(Sponsored)"))
        XCTAssertTrue(sanitized.contains("example.com##.ad-slot"))
        XCTAssertTrue(sanitized.contains("set-constant"))
        XCTAssertTrue(sanitized.contains("example.com#$#.ad"))
    }

    func testExtendedCSSEventTrackerReusePatchPreventsListenerLeak() {
        guard let data = AdBlockStorage.loadBundledAdBlockResource(named: "extended-css.min", extension: "js"),
              let raw = String(data: data, encoding: .utf8)
        else {
            return XCTFail("Missing bundled extended-css.min.js")
        }

        let leakNeedle =
            #"const r=new Mr;r.isIgnoredEventType()&&function(e){return!e.some((e=>"attributes"!==e.type))}(t)||(e.eventTracker=r,e.scheduler.run())"#
        let reuseNeedle =
            #"if(!e.eventTracker)e.eventTracker=new Mr;e.eventTracker.isIgnoredEventType()&&function(e){return!e.some((e=>"attributes"!==e.type))}(t)||e.scheduler.run()"#

        XCTAssertTrue(raw.contains(leakNeedle), "Upstream extended-css still has EventTracker leak pattern")
        let patched = AdBlockScriptletRuntime.applyExtendedCSSPerformancePatches(to: raw)
        XCTAssertFalse(patched.contains(leakNeedle), "Leak pattern must be patched out")
        XCTAssertTrue(patched.contains(reuseNeedle), "Patched source must reuse a single EventTracker")
        XCTAssertTrue(patched.contains(#"e(Ir,"THROTTLE_DELAY_MS",1200);"#))
        XCTAssertTrue(patched.contains("s.protectionObserver=null"))
        XCTAssertTrue(patched.contains("__linoAbScrollUntil") || patched.contains("window.__linoAbScrollUntil") || patched.contains("_s=window.__linoAbScrollUntil"))
        XCTAssertTrue(
            AdBlockScriptletRuntime.isPathologicalCSSSelectorRule(
                #"div[class*=" "][style^="width: 1px; height: 1px"] { display: block !important; }"#
            )
        )
        XCTAssertFalse(AdBlockScriptletRuntime.isPathologicalCSSSelectorRule(".ad-banner { display: none !important; }"))
    }

    func testExtendedCSSRunsOnlyInMainFrameAtDocumentEnd() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-fe-split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let advancedRules = """
        example.com##.sponsored-card
        example.com#?#div:contains(Sponsored)
        """
        let webExt = try WebExtension(containerURL: tmpDir, version: SafariVersion.autodetect())
        _ = try webExt.buildFilterEngine(rules: advancedRules)

        let url = try XCTUnwrap(URL(string: "https://example.com/feed"))
        let config = try XCTUnwrap(webExt.lookup(pageUrl: url, topUrl: nil))
        let built = try XCTUnwrap(AdBlockScriptletRuntime.shared.buildUserScripts(for: config, pageURL: url))

        XCTAssertEqual(built.scripts.count, 2)
        XCTAssertEqual(built.scripts[0].injectionTime, .atDocumentStart)
        XCTAssertFalse(built.scripts[0].isForMainFrameOnly)
        XCTAssertEqual(built.scripts[1].injectionTime, .atDocumentEnd)
        XCTAssertTrue(built.scripts[1].isForMainFrameOnly)
        XCTAssertFalse(built.fingerprint.isEmpty)
        XCTAssertTrue(built.scripts[1].source.contains(#"e(Ir,"THROTTLE_DELAY_MS",1200);"#))
        XCTAssertTrue(built.scripts[1].source.contains("__linoAbScrollUntil"))
        XCTAssertTrue(built.scripts[1].source.contains("s.protectionObserver=null"))
        XCTAssertFalse(built.scripts[1].source.contains(#"attributeFilter:["id","class"]"#))
        XCTAssertFalse(built.scripts[1].source.contains(#""mousemove""#))

        // Pure native CSS `:has()` rules are promoted to static `<style>` without loading extended-css.min.js
        XCTAssertTrue(AdBlockScriptletRuntime.isNativeCompatibleCSS(#"div[data-testid="inlinePrompt"]:has(> div > a[href="/i/premium_sign_up"])"#))
        XCTAssertFalse(AdBlockScriptletRuntime.isNativeCompatibleCSS(#"h2[role="heading"]:contains(/Promoted/)"#))
        XCTAssertFalse(AdBlockScriptletRuntime.isNativeCompatibleCSS(#"#layers a[href$="/cookies"]:upward(2)"#))
        XCTAssertEqual(
            AdBlockScriptletRuntime.rewriteSimpleUpwardSelector(
                "ytd-rich-grid-renderer ytd-rich-item-renderer div > ytd-display-ad-renderer:upward(2)"
            ),
            "ytd-rich-grid-renderer ytd-rich-item-renderer:has(> div > ytd-display-ad-renderer)"
        )
        XCTAssertTrue(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||sst.randomshop.com^$third-party"))
        XCTAssertFalse(AdBlockFilterUpdater.isBareSubdomainCNAMETrackerRule("||doubleclick.net^$third-party"))
    }

    func testPruneStaleRuleListsRemovesLegacyAndOrphanedLists() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = try XCTUnwrap(WKContentRuleListStore(url: tmpDir))
        let minimalJSON = #"[{"trigger":{"url-filter":".*example\\.invalid"},"action":{"type":"block"}}]"#

        var meta = AdBlockMetadata()
        meta.compilerVersion = AdBlockMetadata.currentCompilerVersion
        meta.bucketHashes[AdBlockBucket.ads.rawValue] = "keephash1234"
        let validID = meta.ruleListIdentifier(for: .ads)
        let legacyV1ID = "com.vellumbrowser.adblock.privacy.oldv1hash"
        let orphanedV2ID = "com.vellumbrowser.adblock.v2.ads.oldhash9999"
        let unrelatedID = "com.vellumbrowser.other.list"

        for id in [validID, legacyV1ID, orphanedV2ID, unrelatedID] {
            let exp = expectation(description: "compile \(id)")
            DispatchQueue.main.async {
                store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: minimalJSON) { list, error in
                    XCTAssertNil(error)
                    XCTAssertNotNil(list)
                    exp.fulfill()
                }
            }
            wait(for: [exp], timeout: 5)
        }

        let engine = AdBlockEngine(storage: AdBlockStorage(rootURL: tmpDir), ruleListStore: store)
        let pruneExp = expectation(description: "prune stale rule lists")
        engine.pruneStaleRuleLists(keeping: meta) {
            pruneExp.fulfill()
        }
        wait(for: [pruneExp], timeout: 5)

        let checkExp = expectation(description: "check remaining identifiers")
        var remaining: Set<String> = []
        DispatchQueue.main.async {
            store.getAvailableContentRuleListIdentifiers { ids in
                remaining = Set(ids ?? [])
                checkExp.fulfill()
            }
        }
        wait(for: [checkExp], timeout: 5)

        XCTAssertTrue(remaining.contains(validID))
        XCTAssertTrue(remaining.contains(unrelatedID))
        XCTAssertFalse(remaining.contains(legacyV1ID))
        XCTAssertFalse(remaining.contains(orphanedV2ID))
    }

    func testOptimizeSafariRulesJSONScopesCSSAndCoalescesExceptions() throws {
        let inputRules: [[String: Any]] = [
            // Global CSS mixing fast #id/.class with pathological [style*=] / combinators
            [
                "trigger": ["url-filter": ".*"],
                "action": [
                    "type": "css-display-none",
                    "selector": "#ad-top, .banner-ad, [style*=\"position: fixed\"], div > a[href^=\"https://ads.\"]"
                ]
            ],
            // Global CSS with ONLY expensive selectors -> dropped completely
            [
                "trigger": ["url-filter": ".*"],
                "action": [
                    "type": "css-display-none",
                    "selector": "[style*=\"left: -43px\"], body > div.popup + div[id]"
                ]
            ],
            // Domain-scoped CSS -> preserved in full AND scoped to document
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*example.com"]],
                "action": [
                    "type": "css-display-none",
                    "selector": "div[data-ad=\"1\"] > span.promo"
                ]
            ],
            // Pre-block $elemhide exceptions -> scoped to document AND coalesced into 1 rule
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*site-a.com"]],
                "action": ["type": "ignore-previous-rules"]
            ],
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*site-b.com"]],
                "action": ["type": "ignore-previous-rules"]
            ],
            // URL block rule -> NOT restricted to document
            [
                "trigger": ["url-filter": "^[^:]+://+([^:/]+\\.)?doubleclick\\.net[/:]"],
                "action": ["type": "block"]
            ],
            // Post-block URL allowlist exceptions -> NOT restricted to document, still coalesced
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*allow-a.com"]],
                "action": ["type": "ignore-previous-rules"]
            ],
            [
                "trigger": ["url-filter": ".*", "if-domain": ["*allow-b.com"]],
                "action": ["type": "ignore-previous-rules"]
            ]
        ]

        let inputData = try JSONSerialization.data(withJSONObject: inputRules)
        let inputJSON = try XCTUnwrap(String(data: inputData, encoding: .utf8))
        let result = AdBlockFilterUpdater.optimizeSafariRulesJSON(inputJSON)

        let outData = try XCTUnwrap(result.json.data(using: .utf8))
        let outRules = try XCTUnwrap(JSONSerialization.jsonObject(with: outData) as? [[String: Any]])
        XCTAssertEqual(result.ruleCount, outRules.count)
        XCTAssertEqual(outRules.count, 5)

        // 0: global CSS kept only #ad-top, .banner-ad; https-only + top-frame + document (not coalesced)
        XCTAssertEqual((outRules[0]["action"] as? [String: Any])?["selector"] as? String, "#ad-top, .banner-ad")
        XCTAssertEqual((outRules[0]["trigger"] as? [String: Any])?["resource-type"] as? [String], ["document"])
        XCTAssertEqual((outRules[0]["trigger"] as? [String: Any])?["url-filter"] as? String, "^https?://")
        XCTAssertEqual((outRules[0]["trigger"] as? [String: Any])?["load-context"] as? [String], ["top-frame"])

        // 1: domain-scoped CSS kept complex selector intact and added resource-type: ["document"]
        XCTAssertEqual((outRules[1]["action"] as? [String: Any])?["selector"] as? String, "div[data-ad=\"1\"] > span.promo")
        XCTAssertEqual((outRules[1]["trigger"] as? [String: Any])?["resource-type"] as? [String], ["document"])
        XCTAssertNil((outRules[1]["trigger"] as? [String: Any])?["load-context"])

        // 2: pre-block $elemhide exceptions coalesced + scoped to ["document"]
        XCTAssertEqual((outRules[2]["trigger"] as? [String: Any])?["resource-type"] as? [String], ["document"])
        XCTAssertEqual((outRules[2]["trigger"] as? [String: Any])?["if-domain"] as? [String], ["*site-a.com", "*site-b.com"])

        // 3: block rule has no resource-type forced
        XCTAssertEqual((outRules[3]["action"] as? [String: Any])?["type"] as? String, "block")
        XCTAssertNil((outRules[3]["trigger"] as? [String: Any])?["resource-type"])

        // 4: post-block allowlist exceptions coalesced without restricting resource-type
        XCTAssertNil((outRules[4]["trigger"] as? [String: Any])?["resource-type"])
        XCTAssertEqual((outRules[4]["trigger"] as? [String: Any])?["if-domain"] as? [String], ["*allow-a.com", "*allow-b.com"])
    }
}
