import ContentBlockerConverter
import FilterEngine
import Foundation
import WebKit

final class AdBlockScriptletRuntime {
    static let shared = AdBlockScriptletRuntime()

    private struct CoreLibsPayload: Decodable {
        struct Entry: Decodable {
            let names: [String]
            let scriptlet: String
        }

        let version: String
        let scriptlets: [Entry]
    }

    private let lock = NSLock()
    private var scriptletsByName: [String: String]?
    private var scriptletsVersion: String = "2.3.1"
    private var cachedExtendedCSSSource: String?

    private func ensureScriptletsLoaded() -> (version: String, map: [String: String]) {
        lock.lock()
        if let scriptletsByName {
            let version = scriptletsVersion
            lock.unlock()
            return (version, scriptletsByName)
        }
        lock.unlock()

        var loadedMap: [String: String] = [:]
        var loadedVersion = "2.3.1"

        if let gzData = AdBlockStorage.loadBundledAdBlockResource(named: "scriptlets.corelibs", extension: "json.gz"),
           let jsonData = AdBlockStorage.gunzip(gzData),
           let payload = try? JSONDecoder().decode(CoreLibsPayload.self, from: jsonData)
        {
            loadedVersion = payload.version
            for entry in payload.scriptlets {
                for name in entry.names {
                    loadedMap[name] = entry.scriptlet
                }
            }
        }

        lock.lock()
        scriptletsByName = loadedMap
        scriptletsVersion = loadedVersion
        lock.unlock()
        return (loadedVersion, loadedMap)
    }

    private func extendedCSSSource() -> String? {
        lock.lock()
        if let cachedExtendedCSSSource {
            lock.unlock()
            return cachedExtendedCSSSource
        }
        lock.unlock()

        guard let data = AdBlockStorage.loadBundledAdBlockResource(named: "extended-css.min", extension: "js"),
              let rawSource = String(data: data, encoding: .utf8)
        else {
            return nil
        }

        let source = Self.applyExtendedCSSPerformancePatches(to: rawSource)

        lock.lock()
        cachedExtendedCSSSource = source
        lock.unlock()
        return source
    }

    /// Reduces main-thread overhead of `extended-css.min.js` on complex React/SPA timelines (e.g. X, Reddit, YouTube):
    /// 1. **Critical:** reuse a single `EventTracker` across MutationObserver callbacks (listener leak).
    /// 2. Raises scan throttle and defers scans while the user is scrolling/wheeling.
    /// 3. Dedupes `affectedElements.rules` pushes and disables per-node style MutationObservers (`jr`).
    /// 4. Stops observing `id`/`class` attribute mutations; trims high-frequency EventTracker listeners.
    static func applyExtendedCSSPerformancePatches(to rawSource: String) -> String {
        var patched = rawSource
        // Upstream leak: every mutation does `const r=new Mr; ... e.eventTracker=r` and never stops the previous
        // tracker. Reuse one instance for the ExtendedCss lifetime (Dr() still stopTracking on dispose).
        patched = patched.replacingOccurrences(
            of: #"const r=new Mr;r.isIgnoredEventType()&&function(e){return!e.some((e=>"attributes"!==e.type))}(t)||(e.eventTracker=r,e.scheduler.run())"#,
            with: #"if(!e.eventTracker)e.eventTracker=new Mr;e.eventTracker.isIgnoredEventType()&&function(e){return!e.some((e=>"attributes"!==e.type))}(t)||e.scheduler.run()"#
        )
        patched = patched.replacingOccurrences(
            of: #"e(Ir,"THROTTLE_DELAY_MS",150);"#,
            with: #"e(Ir,"THROTTLE_DELAY_MS",1200);"#
        )
        // Defer full-DOM rescans while scrolling — SPA feeds otherwise hitch every throttle window.
        patched = patched.replacingOccurrences(
            of: #"executeCallback(){this.lastRunTime=performance.now(),Ar(this.timerId)&&(clearTimeout(this.timerId),delete this.timerId),this.callback()}"#,
            with: #"executeCallback(){var _s=window.__linoAbScrollUntil||0;if(_s&&performance.now()<_s){this.timerId=window.setTimeout(this.executeCallback,Math.max(50,_s-performance.now()));return}this.lastRunTime=performance.now(),Ar(this.timerId)&&(clearTimeout(this.timerId),delete this.timerId),this.callback()}"#
        )
        // Prevent unbounded rules[] growth on long-lived SPA documents.
        patched = patched.replacingOccurrences(
            of: #"if(s)s.rules.push(t),_r(e,s);"#,
            with: #"if(s){if(-1===s.rules.indexOf(t))s.rules.push(t);_r(e,s);}"#
        )
        // Per-hidden-node style MutationObservers are extremely expensive on ad-heavy feeds.
        patched = patched.replacingOccurrences(
            of: #"s.protectionObserver||(s.protectionObserver=jr(s.node,s.rules))"#,
            with: #"s.protectionObserver||(s.protectionObserver=null)"#
        )
        patched = patched.replacingOccurrences(
            of: #"e.domMutationObserver.observe(document,{childList:!0,subtree:!0,attributes:!0,attributeFilter:["id","class"]})"#,
            with: #"e.domMutationObserver.observe(document,{childList:!0,subtree:!0})"#
        )
        patched = patched.replacingOccurrences(
            of: #"Cr=["keydown","keypress","keyup","auxclick","click","contextmenu","dblclick","mousedown","mouseenter","mouseleave","mousemove","mouseover","mouseout","mouseup","pointerlockchange","pointerlockerror","select","wheel"]"#,
            with: #"Cr=["click","keydown"]"#
        )
        patched = patched.replacingOccurrences(
            of: #"this.trackedEvents.forEach((e=>{document.documentElement.addEventListener(e,this.trackEvent,!0)}))"#,
            with: #"this.trackedEvents.forEach((e=>{document.documentElement.addEventListener(e,this.trackEvent,{capture:!0,passive:!0})}))"#
        )
        patched = patched.replacingOccurrences(
            of: #"this.trackedEvents.forEach((e=>{document.documentElement.removeEventListener(e,this.trackEvent,!0)}))"#,
            with: #"this.trackedEvents.forEach((e=>{document.documentElement.removeEventListener(e,this.trackEvent,{capture:!0})}))"#
        )
        return patched
    }

    /// Rewrites simple trailing `:upward(N)` selectors into native `:has()` so WebKit can hide ads
    /// without loading the ExtendedCss JS runtime (notably YouTube's single `:upward(2)` rule).
    static func rewriteSimpleUpwardSelector(_ selector: String) -> String? {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let upwardRange = trimmed.range(of: #":upward\(([1-9]\d*)\)\s*$"#, options: .regularExpression) else {
            return nil
        }
        let nString = trimmed[upwardRange]
            .dropFirst(":upward(".count)
            .prefix(while: { $0.isNumber })
        guard let n = Int(nString), (1...3).contains(n) else { return nil }
        let head = String(trimmed[..<upwardRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty else { return nil }
        // Require a trailing `Parent > Subject` so the DOM parent chain is explicit.
        guard let gt = head.range(of: ">", options: .backwards) else { return nil }
        let subject = head[gt.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let left = head[..<gt.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !subject.isEmpty, !subject.contains(" "), !left.isEmpty else { return nil }
        let compounds = left.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
        // Need the host (Nth ancestor) plus (N-1) intermediate compounds before `> subject`.
        guard compounds.count >= n else { return nil }
        let hostIndex = compounds.count - n
        let prefix = compounds[..<hostIndex].joined(separator: " ")
        let host = compounds[hostIndex]
        var chain = Array(compounds[(hostIndex + 1)...])
        chain.append(subject)
        let hasInner = chain.joined(separator: " > ")
        if prefix.isEmpty {
            return "\(host):has(> \(hasInner))"
        }
        return "\(prefix) \(host):has(> \(hasInner))"
    }

    /// Returns `true` when an extended-CSS entry only uses standard CSS (such as native `:has()` / `:not()` / `:is()`
    /// supported natively by WebKit) and does not require the JavaScript `ExtendedCss` runtime.
    static func isNativeCompatibleCSS(_ rule: String) -> Bool {
        let lower = rule.lowercased()
        let nonStandardTokens = [
            ":contains(",
            ":-abp-",
            ":has-text(",
            ":upward(",
            ":matches-css",
            ":matches-attr",
            ":matches-property",
            ":matches-path",
            ":xpath(",
            ":nth-ancestor(",
            ":remove(",
            "remove:",
            "[-ext-",
            ":if(",
            ":if-not(",
            ":watch-attr"
        ]
        return !nonStandardTokens.contains(where: { lower.contains($0) })
    }

    func lookupScriptlet(named name: String) -> String? {
        ensureScriptletsLoaded().map[name]
    }

    func buildUserScript(
        for configuration: WebExtension.Configuration,
        pageURL: URL
    ) -> WKUserScript? {
        let source = buildScriptSource(for: configuration, pageURL: pageURL)
        guard let source, !source.isEmpty else { return nil }
        return WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        )
    }

    /// Splits early scriptlets/CSS (`atDocumentStart`) from heavy extended-CSS (`atDocumentEnd`,
    /// main-frame-only) so iframes never parse `extended-css.min.js` and FCP is never blocked.
    func buildUserScripts(
        for configuration: WebExtension.Configuration,
        pageURL: URL
    ) -> (scripts: [WKUserScript], fingerprint: String)? {
        let earlySource = buildEarlyScriptSource(for: configuration, pageURL: pageURL)
        let extendedCSSScriptSource = buildExtendedCSSScriptSource(for: configuration)

        var scripts: [WKUserScript] = []
        var fingerprintParts: [String] = []

        if let earlySource, !earlySource.isEmpty {
            scripts.append(
                WKUserScript(
                    source: earlySource,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false,
                    in: .page
                )
            )
            fingerprintParts.append(AdBlockStorage.shortHash(of: earlySource))
        }

        if let extendedCSSScriptSource, !extendedCSSScriptSource.isEmpty {
            scripts.append(
                WKUserScript(
                    source: extendedCSSScriptSource,
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true,
                    in: .page
                )
            )
            fingerprintParts.append(AdBlockStorage.shortHash(of: extendedCSSScriptSource))
        }

        guard !scripts.isEmpty else { return nil }
        return (scripts, fingerprintParts.joined(separator: ":"))
    }

    func buildScriptSource(
        for configuration: WebExtension.Configuration,
        pageURL: URL
    ) -> String? {
        var blocks: [String] = []
        if let early = buildEarlyScriptSource(for: configuration, pageURL: pageURL) {
            blocks.append(early)
        }
        if let ext = buildExtendedCSSScriptSource(for: configuration) {
            blocks.append(ext)
        }
        guard !blocks.isEmpty else { return nil }
        return blocks.joined(separator: "\n")
    }

    private func buildEarlyScriptSource(
        for configuration: WebExtension.Configuration,
        pageURL: URL
    ) -> String? {
        let rewrittenExtended = configuration.extendedCss.map { rule -> String in
            if let rewritten = Self.rewriteSimpleUpwardSelector(rule) {
                return rewritten
            }
            return rule
        }
        let promotedNativeCSS = rewrittenExtended.filter { Self.isNativeCompatibleCSS($0) }
        let combinedCSS = configuration.css + promotedNativeCSS
        let hasCSS = !combinedCSS.isEmpty
        let hasScriptlets = !configuration.scriptlets.isEmpty
        guard hasCSS || hasScriptlets else { return nil }

        var blocks: [String] = []
        let domainName = pageURL.host ?? ""

        // 1. Scriptlets (run synchronously at document_start, only matched functions included)
        if hasScriptlets {
            let (version, map) = ensureScriptletsLoaded()
            var scriptletCalls: [String] = []
            for item in configuration.scriptlets {
                guard let fnBody = map[item.name] else { continue }
                let sourceObj: [String: Any] = [
                    "name": item.name,
                    "args": item.args,
                    "verbose": false,
                    "engine": "lino",
                    "version": version,
                    "domainName": domainName,
                    "uniqueId": "lino-\(item.name)"
                ]
                guard let sourceJSON = Self.jsonString(sourceObj),
                      let argsJSON = Self.jsonString(item.args)
                else { continue }

                scriptletCalls.append(
                    "try { (\(fnBody))(\(sourceJSON), \(argsJSON)); } catch (_) {}"
                )
            }
            if !scriptletCalls.isEmpty {
                blocks.append(scriptletCalls.joined(separator: "\n"))
            }
        }

        // 2. Standard CSS hiding, native `:has()`, & cssInject rules
        if hasCSS {
            let cssRules = Self.normalizeCSSRules(combinedCSS)
            if !cssRules.isEmpty, let cssText = Self.jsonStringLiteral(cssRules.joined(separator: "\n")) {
                blocks.append("""
                (function () {
                    var cssText = \(cssText);
                    function injectStyle() {
                        var root = document.head || document.documentElement;
                        if (!root) return false;
                        if (document.getElementById('__lino-ab-css')) return true;
                        var style = document.createElement('style');
                        style.id = '__lino-ab-css';
                        style.textContent = cssText;
                        root.appendChild(style);
                        return true;
                    }
                    if (!injectStyle()) {
                        var obs = new MutationObserver(function () {
                            if (injectStyle()) obs.disconnect();
                        });
                        obs.observe(document, { childList: true });
                    }
                })();
                """)
            }
        }

        guard !blocks.isEmpty else { return nil }
        return """
        (function () {
            var protocol = location.protocol;
            if (protocol !== 'http:' && protocol !== 'https:') return;
        \(blocks.joined(separator: "\n"))
        })();
        """
    }

    private func buildExtendedCSSScriptSource(
        for configuration: WebExtension.Configuration
    ) -> String? {
        let rewrittenExtended = configuration.extendedCss.map { rule -> String in
            if let rewritten = Self.rewriteSimpleUpwardSelector(rule) {
                return rewritten
            }
            return rule
        }
        let jsOnlyExtended = rewrittenExtended.filter { !Self.isNativeCompatibleCSS($0) }
        guard !jsOnlyExtended.isEmpty,
              let extLib = extendedCSSSource()
        else {
            return nil
        }

        let extRules = Self.normalizeCSSRules(jsOnlyExtended)
        guard !extRules.isEmpty, let extRulesJSON = Self.jsonString(extRules) else {
            return nil
        }

        return """
        (function () {
            if (window !== window.top) return;
            var protocol = location.protocol;
            if (protocol !== 'http:' && protocol !== 'https:') return;
            window.__linoAbScrollUntil = 0;
            var markScroll = function () { window.__linoAbScrollUntil = performance.now() + 900; };
            window.addEventListener('scroll', markScroll, { capture: true, passive: true });
            window.addEventListener('wheel', markScroll, { capture: true, passive: true });
            var rules = \(extRulesJSON);
            function applyExt() {
                try {
                    \(extLib)
                    if (typeof ExtendedCss !== 'undefined') {
                        var ext = new ExtendedCss({ cssRules: rules });
                        ext.apply();
                    }
                } catch (_) {}
            }
            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', applyExt, { once: true });
            } else {
                applyExt();
            }
        })();
        """
    }

    private static func normalizeCSSRules(_ entries: [String]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(entries.count)
        for entry in entries {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            // Drop unbucketable attribute-substring selectors that force WebKit StyleResolver to scan
            // every matching tag on each style recalc (catastrophic on React/jQuery Speedometer suites).
            if isPathologicalCSSSelectorRule(trimmed) {
                continue
            }
            if trimmed.contains("{") {
                result.append(trimmed)
            } else {
                result.append("\(trimmed) { display: none !important; }")
            }
        }
        return result
    }

    /// True for rules whose selectors cannot be hashed into `#id`/`.class` buckets and instead sit on a
    /// tag bucket with attribute substring matching (e.g. `div[class*=" "][style^="width: 1px; ..."]`).
    static func isPathologicalCSSSelectorRule(_ rule: String) -> Bool {
        let selectorPart: Substring
        if let brace = rule.firstIndex(of: "{") {
            selectorPart = rule[..<brace]
        } else {
            selectorPart = Substring(rule)
        }
        for rawSelector in selectorPart.split(separator: ",") {
            let selector = rawSelector.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selector.isEmpty else { continue }
            if selector.contains("*=") || selector.contains("^=") || selector.contains("$=") {
                return true
            }
        }
        return false
    }

    private static func jsonStringLiteral(_ string: String) -> String? {
        guard let data = try? JSONEncoder().encode(string) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func jsonString(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let str = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return str
    }
}
