import Foundation

enum BrowserEnvironmentScriptBuilder {
    private static let cacheLock = NSLock()
    private static var scriptSourceCache: [String: String] = [:]

    private static let zhFonts = [
        "pingfang", "songti", "heiti", "kaiti", "fangsong", "yuanti", "lantinghei",
        "baoli", "wawati", "weibei", "xingkai", "libian", "hannotate", "hanzipen",
        "stheiti", "stsong", "stkaiti", "stfangsong", "simsun", "nsimsun", "simhei",
        "microsoft yahei", "yahei", "microsoft jhenghei", "jhenghei", "mingliu", "pmingliu",
        "dengxian", "fangzheng", "fz", "misans",
        "harmonyos", "oppo sans", "alibaba", "puhuiti", "apple ligothic", "apple lisung",
        "biaukai", "lihei", "lisong", "hiragino sans gb", "source han", "noto sans sc",
        "noto sans tc", "noto serif sc", "noto serif tc", "wenquanyi", "华文", "微软雅黑",
        "微軟正黑", "新細明體", "宋体", "黑体", "楷体", "仿宋", "苹方", "冬青黑"
    ]

    private static let jaFonts = [
        "hiragino", "yu gothic", "yugothic", "yu mincho", "yumincho", "osaka",
        "meiryo", "ms gothic", "ms mincho", "ms pgothic", "ms pmincho",
        "noto sans jp", "noto serif jp", "ヒラギノ", "游ゴシック", "游明朝"
    ]

    private static let koFonts = [
        "apple sd gothic", "nanum", "malgun", "batang", "dotum", "gulim", "gungsuh",
        "noto sans kr", "noto serif kr", "맑은 고딕", "나눔"
    ]

    static func userScripts(for settings: SpaceEnvironmentSettings) -> [BrowserUserScript] {
        guard settings.isIsolationEnabled else { return [] }
        let source = buildScriptSource(for: settings)
        guard !source.isEmpty else { return [] }
        return [
            BrowserUserScript(
                name: "lino-space-environment",
                source: source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        ]
    }

    static func buildScriptSource(for settings: SpaceEnvironmentSettings) -> String {
        guard settings.isIsolationEnabled else { return "" }

        let preset = settings.effectivePreset
        let timezone = settings.effectiveTimezone
        let languages = settings.effectiveLanguages

        var compactPayload: [String: Any] = [
            "fontIsolation": settings.fontIsolationEnabled,
            "preventWebRTCLeak": settings.preventWebRTCLeak
        ]
        if let preset {
            compactPayload["screenWidth"] = preset.screenWidth
            compactPayload["screenHeight"] = preset.screenHeight
            compactPayload["availHeightOffset"] = preset.availHeightOffset
            compactPayload["dpr"] = preset.devicePixelRatio
            compactPayload["colorGamut"] = preset.colorGamut.rawValue
            compactPayload["supportsHDR"] = preset.supportsHDR
            compactPayload["hardwareConcurrency"] = preset.hardwareConcurrency
            compactPayload["deviceMemory"] = preset.deviceMemory
            compactPayload["webglVendor"] = preset.webglVendor
            compactPayload["webglRenderer"] = preset.webglRenderer
        }
        if let timezone {
            compactPayload["timezone"] = timezone
        }
        if let languages {
            compactPayload["languages"] = languages
        }
        guard let jsonData = try? JSONSerialization.data(
            withJSONObject: compactPayload,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ),
              let jsonString = String(data: jsonData, encoding: .utf8)
        else {
            return ""
        }

        cacheLock.lock()
        if let cached = scriptSourceCache[jsonString] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        // Skip Date/Intl timezone patches when the spoofed zone matches the host — zero tax.
        let timezoneNeedsPatch = timezone.map { $0 != TimeZone.current.identifier } ?? false
        let built = buildScriptTemplate(
            jsonString: jsonString,
            hasPreset: preset != nil,
            hasLanguages: (languages?.isEmpty == false),
            hasTimezone: timezoneNeedsPatch,
            fontIsolation: settings.fontIsolationEnabled,
            preventWebRTCLeak: settings.preventWebRTCLeak,
            primaryLanguage: languages?.first?.lowercased()
        )
        cacheLock.lock()
        if scriptSourceCache.count > 64 {
            scriptSourceCache.removeAll()
        }
        scriptSourceCache[jsonString] = built
        cacheLock.unlock()
        return built
    }

    private static func precompiledFontRegexLiteral(for primaryLanguage: String?) -> String? {
        guard let primaryLanguage else { return nil }
        return precompiledFontRegexLiteral(
            excludeZH: primaryLanguage.hasPrefix("zh"),
            excludeJA: primaryLanguage.hasPrefix("ja"),
            excludeKO: primaryLanguage.hasPrefix("ko")
        )
    }

    private static func precompiledFontRegexLiteral(
        excludeZH: Bool,
        excludeJA: Bool,
        excludeKO: Bool
    ) -> String {
        var keywords: [String] = []
        if !excludeZH { keywords.append(contentsOf: zhFonts) }
        if !excludeJA { keywords.append(contentsOf: jaFonts) }
        if !excludeKO { keywords.append(contentsOf: koFonts) }
        guard !keywords.isEmpty else { return "/$^/" }
        let escaped = keywords.map { keyword -> String in
            NSRegularExpression.escapedPattern(for: keyword).replacingOccurrences(of: "/", with: "\\/")
        }
        return "/\(escaped.joined(separator: "|"))/i"
    }

    private static func buildScriptTemplate(
        jsonString: String,
        hasPreset: Bool,
        hasLanguages: Bool,
        hasTimezone: Bool,
        fontIsolation: Bool,
        preventWebRTCLeak: Bool,
        primaryLanguage: String?
    ) -> String {
        var sections: [String] = []

        sections.append("""
        (function() {
            'use strict';
            if (window !== window.top) {
                var __linoEnvProto = location.protocol;
                if (__linoEnvProto !== 'http:' && __linoEnvProto !== 'https:') return;
            }
            const cfg = \(jsonString);

            const nativeNames = new WeakMap();
            const origFnToString = Function.prototype.toString;
            const patchedToString = function() {
                const name = nativeNames.get(this);
                if (name !== undefined) {
                    return 'function ' + name + '() { [native code] }';
                }
                return origFnToString.call(this);
            };
            nativeNames.set(patchedToString, 'toString');
            try {
                Object.defineProperty(Function.prototype, 'toString', {
                    value: patchedToString,
                    writable: true,
                    configurable: true
                });
            } catch (_) {}

            const markNative = (fn, name) => {
                if (typeof fn === 'function') {
                    nativeNames.set(fn, name);
                }
                return fn;
            };

            const defineReadOnly = (obj, prop, getter) => {
                if (!obj) return;
                try {
                    const wrappedGetter = markNative(getter, 'get ' + prop);
                    Object.defineProperty(obj, prop, {
                        get: wrappedGetter,
                        enumerable: true,
                        configurable: true
                    });
                } catch (_) {}
            };
        """)

        if hasPreset {
            sections.append("""
            // 1. Mac Model Display & Hardware
            if (cfg.screenWidth && cfg.screenHeight) {
                const availOffset = cfg.availHeightOffset || 25;
                const colorDepth = cfg.colorGamut === 'p3' ? 30 : 24;
                const scrProto = window.Screen && Screen.prototype;
                defineReadOnly(scrProto, 'width', () => Math.max(cfg.screenWidth, window.outerWidth || 0));
                defineReadOnly(scrProto, 'height', () => Math.max(cfg.screenHeight, window.outerHeight || 0));
                defineReadOnly(scrProto, 'availWidth', () => Math.max(cfg.screenWidth, window.outerWidth || 0));
                defineReadOnly(scrProto, 'availHeight', () => Math.max(Math.max(0, cfg.screenHeight - availOffset), window.outerHeight || 0));
                defineReadOnly(scrProto, 'colorDepth', () => colorDepth);
                defineReadOnly(scrProto, 'pixelDepth', () => colorDepth);
            }

            if (typeof cfg.dpr === 'number') {
                defineReadOnly(window, 'devicePixelRatio', () => cfg.dpr);
            }

            if (typeof cfg.hardwareConcurrency === 'number') {
                defineReadOnly(Navigator.prototype, 'hardwareConcurrency', () => cfg.hardwareConcurrency);
            }
            if (typeof cfg.deviceMemory === 'number' && 'deviceMemory' in navigator) {
                defineReadOnly(Navigator.prototype, 'deviceMemory', () => cfg.deviceMemory);
            }
            defineReadOnly(Navigator.prototype, 'vendor', () => 'Apple Computer, Inc.');

            if ((cfg.colorGamut || typeof cfg.supportsHDR === 'boolean') && window.matchMedia) {
                const hostP3 = window.matchMedia('(color-gamut: p3)').matches;
                const hostHDR = window.matchMedia('(dynamic-range: high)').matches;
                const wantP3 = cfg.colorGamut === 'p3';
                const wantHDR = Boolean(cfg.supportsHDR);
                // Host already matches the spoofed profile — leave native matchMedia alone.
                if (hostP3 !== wantP3 || hostHDR !== wantHDR) {
                    const origMatchMedia = window.matchMedia;
                    window.matchMedia = markNative(function(query) {
                        const mql = origMatchMedia.call(window, query);
                        if (typeof query !== 'string') return mql;
                        if (query.indexOf('gamut') === -1 && query.indexOf('range') === -1 &&
                            query.indexOf('GAMUT') === -1 && query.indexOf('RANGE') === -1) {
                            return mql;
                        }
                        const q = query.toLowerCase();
                        let overrideMatch = null;
                        if (q.indexOf('color-gamut: p3') !== -1) {
                            overrideMatch = wantP3;
                        } else if (q.indexOf('color-gamut: srgb') !== -1) {
                            overrideMatch = true;
                        } else if (q.indexOf('dynamic-range: high') !== -1) {
                            overrideMatch = wantHDR;
                        } else if (q.indexOf('dynamic-range: standard') !== -1) {
                            overrideMatch = !wantHDR;
                        }
                        if (overrideMatch === null) return mql;
                        return Object.create(mql, {
                            matches: { value: overrideMatch, enumerable: true }
                        });
                    }, 'matchMedia');
                }
            }

            // 2. WebGL Vendor & Renderer
            if (cfg.webglVendor || cfg.webglRenderer) {
                const patchWebGL = (proto) => {
                    if (!proto || !proto.getParameter) return;
                    const origGetParameter = proto.getParameter;
                    proto.getParameter = markNative(function(param) {
                        if (param === 37445 && cfg.webglVendor) return cfg.webglVendor;
                        if (param === 37446 && cfg.webglRenderer) return cfg.webglRenderer;
                        return origGetParameter.apply(this, arguments);
                    }, 'getParameter');
                };
                patchWebGL(window.WebGLRenderingContext && WebGLRenderingContext.prototype);
                patchWebGL(window.WebGL2RenderingContext && WebGL2RenderingContext.prototype);
            }
            """)
        }

        if hasLanguages {
            sections.append("""
            // 3. Language & Locale
            if (Array.isArray(cfg.languages) && cfg.languages.length > 0) {
                const frozenLangs = Object.freeze(cfg.languages.slice());
                defineReadOnly(Navigator.prototype, 'language', () => frozenLangs[0]);
                defineReadOnly(Navigator.prototype, 'languages', () => frozenLangs);

                const targetLocale = frozenLangs[0];
                const patchIntlLocale = (Ctor, name, requiresNew) => {
                    if (!Ctor) return null;
                    const proxy = new Proxy(Ctor, {
                        construct(target, args, newTarget) {
                            const nextArgs = Array.prototype.slice.call(args);
                            if (nextArgs[0] === undefined) nextArgs[0] = targetLocale;
                            return Reflect.construct(target, nextArgs, newTarget === proxy ? target : newTarget);
                        },
                        apply(target, thisArg, args) {
                            if (requiresNew) {
                                return Reflect.apply(target, thisArg, args);
                            }
                            const nextArgs = Array.prototype.slice.call(args);
                            if (nextArgs[0] === undefined) nextArgs[0] = targetLocale;
                            return Reflect.apply(target, thisArg, nextArgs);
                        }
                    });
                    nativeNames.set(proxy, name);
                    try {
                        Object.defineProperty(Ctor.prototype, 'constructor', {
                            value: proxy,
                            writable: true,
                            configurable: true,
                            enumerable: false
                        });
                    } catch (_) {}
                    return proxy;
                };
                if (Intl.NumberFormat) Intl.NumberFormat = patchIntlLocale(Intl.NumberFormat, 'NumberFormat', false);
                if (Intl.Collator) Intl.Collator = patchIntlLocale(Intl.Collator, 'Collator', false);
                if (Intl.PluralRules) Intl.PluralRules = patchIntlLocale(Intl.PluralRules, 'PluralRules', true);
                if (Intl.RelativeTimeFormat) Intl.RelativeTimeFormat = patchIntlLocale(Intl.RelativeTimeFormat, 'RelativeTimeFormat', true);
            }
            """)
        }

        if hasTimezone {
            sections.append("""
            // 4. Timezone Alignment (lazy ICU Intl.DateTimeFormat construction per iframe)
            if (cfg.timezone) {
                const targetTZ = cfg.timezone;
                const targetLocale = (Array.isArray(cfg.languages) && cfg.languages[0]) || undefined;
                const defaultDTFOpts = { timeZone: targetTZ };

                const OrigDateTimeFormat = Intl.DateTimeFormat;
                const prepareDTFArgs = (args) => {
                    const nextArgs = Array.prototype.slice.call(args);
                    if (nextArgs[0] === undefined && targetLocale !== undefined) {
                        nextArgs[0] = targetLocale;
                    }
                    const opts = nextArgs[1];
                    if (!opts) {
                        nextArgs[1] = defaultDTFOpts;
                    } else if (!opts.timeZone) {
                        nextArgs[1] = Object.assign({}, opts, defaultDTFOpts);
                    }
                    return nextArgs;
                };
                const PatchedDateTimeFormat = new Proxy(OrigDateTimeFormat, {
                    construct(target, args, newTarget) {
                        return Reflect.construct(target, prepareDTFArgs(args), newTarget === PatchedDateTimeFormat ? target : newTarget);
                    },
                    apply(target, thisArg, args) {
                        return Reflect.apply(target, thisArg, prepareDTFArgs(args));
                    }
                });
                nativeNames.set(PatchedDateTimeFormat, 'DateTimeFormat');
                try {
                    Object.defineProperty(OrigDateTimeFormat.prototype, 'constructor', {
                        value: PatchedDateTimeFormat,
                        writable: true,
                        configurable: true,
                        enumerable: false
                    });
                } catch (_) {}
                Intl.DateTimeFormat = PatchedDateTimeFormat;

                const origResolvedOptions = OrigDateTimeFormat.prototype.resolvedOptions;
                OrigDateTimeFormat.prototype.resolvedOptions = markNative(function() {
                    const res = origResolvedOptions.apply(this, arguments);
                    if (res && !res.timeZone) {
                        res.timeZone = targetTZ;
                    }
                    return res;
                }, 'resolvedOptions');

                let cachedOffsetFmt = null;
                let offsetFmtInit = false;
                const getOffsetFmt = () => {
                    if (!offsetFmtInit) {
                        offsetFmtInit = true;
                        try {
                            cachedOffsetFmt = new OrigDateTimeFormat('en-US', {
                                timeZone: targetTZ,
                                year: 'numeric', month: '2-digit', day: '2-digit',
                                hour: '2-digit', minute: '2-digit', second: '2-digit',
                                hour12: false
                            });
                        } catch (_) {}
                    }
                    return cachedOffsetFmt;
                };

                let cachedToStringFmt = null;
                let toStringFmtInit = false;
                const getToStringFmt = () => {
                    if (!toStringFmtInit) {
                        toStringFmtInit = true;
                        try {
                            cachedToStringFmt = new OrigDateTimeFormat('en-US', {
                                timeZone: targetTZ,
                                weekday: 'short', month: 'short', day: '2-digit', year: 'numeric',
                                hour: '2-digit', minute: '2-digit', second: '2-digit',
                                hour12: false, timeZoneName: 'long'
                            });
                        } catch (_) {}
                    }
                    return cachedToStringFmt;
                };

                const offsetBucketCache = new Map();
                const computeOffsetMinutes = (date) => {
                    const fmt = getOffsetFmt();
                    if (!fmt) return 0;
                    try {
                        const t = date.getTime();
                        if (Number.isNaN(t)) return NaN;
                        const hourBucket = Math.floor(t / 3600000);
                        const cachedOffset = offsetBucketCache.get(hourBucket);
                        if (cachedOffset !== undefined) return cachedOffset;
                        const parts = {};
                        const arr = fmt.formatToParts(date);
                        for (let i = 0; i < arr.length; i++) {
                            parts[arr[i].type] = arr[i].value;
                        }
                        const tzUTC = Date.UTC(
                            Number(parts.year),
                            Number(parts.month) - 1,
                            Number(parts.day),
                            Number(parts.hour === '24' ? '0' : parts.hour),
                            Number(parts.minute),
                            Number(parts.second)
                        );
                        const offset = Math.round((t - tzUTC) / 60000);
                        if (offsetBucketCache.size > 256) offsetBucketCache.clear();
                        offsetBucketCache.set(hourBucket, offset);
                        return offset;
                    } catch (_) {
                        return 0;
                    }
                };

                Date.prototype.getTimezoneOffset = markNative(function() {
                    return computeOffsetMinutes(this);
                }, 'getTimezoneOffset');

                const origToLocaleString = Date.prototype.toLocaleString;
                const origToLocaleDateString = Date.prototype.toLocaleDateString;
                const origToLocaleTimeString = Date.prototype.toLocaleTimeString;

                Date.prototype.toLocaleString = markNative(function(locales, options) {
                    if (options && options.timeZone) {
                        return origToLocaleString.call(this, locales !== undefined ? locales : targetLocale, options);
                    }
                    const opts = options ? Object.assign({}, options, defaultDTFOpts) : defaultDTFOpts;
                    return origToLocaleString.call(this, locales !== undefined ? locales : targetLocale, opts);
                }, 'toLocaleString');
                Date.prototype.toLocaleDateString = markNative(function(locales, options) {
                    if (options && options.timeZone) {
                        return origToLocaleDateString.call(this, locales !== undefined ? locales : targetLocale, options);
                    }
                    const opts = options ? Object.assign({}, options, defaultDTFOpts) : defaultDTFOpts;
                    return origToLocaleDateString.call(this, locales !== undefined ? locales : targetLocale, opts);
                }, 'toLocaleDateString');
                Date.prototype.toLocaleTimeString = markNative(function(locales, options) {
                    if (options && options.timeZone) {
                        return origToLocaleTimeString.call(this, locales !== undefined ? locales : targetLocale, options);
                    }
                    const opts = options ? Object.assign({}, options, defaultDTFOpts) : defaultDTFOpts;
                    return origToLocaleTimeString.call(this, locales !== undefined ? locales : targetLocale, opts);
                }, 'toLocaleTimeString');

                const origDateToString = Date.prototype.toString;
                Date.prototype.toString = markNative(function() {
                    const fmt = getToStringFmt();
                    if (!fmt) return origDateToString.call(this);
                    try {
                        const offsetMin = computeOffsetMinutes(this);
                        const sign = offsetMin <= 0 ? '+' : '-';
                        const absMin = Math.abs(offsetMin);
                        const hh = String(Math.floor(absMin / 60)).padStart(2, '0');
                        const mm = String(absMin % 60).padStart(2, '0');
                        const map = {};
                        const arr = fmt.formatToParts(this);
                        for (let i = 0; i < arr.length; i++) map[arr[i].type] = arr[i].value;
                        const hr = map.hour === '24' ? '00' : map.hour;
                        return `${map.weekday} ${map.month} ${map.day} ${map.year} ${hr}:${map.minute}:${map.second} GMT${sign}${hh}${mm} (${map.timeZoneName || targetTZ})`;
                    } catch (_) {
                        return origDateToString.call(this);
                    }
                }, 'toString');
            }
            """)
        }

        if fontIsolation {
            let regexInitJS: String
            if let literal = precompiledFontRegexLiteral(for: primaryLanguage) {
                regexInitJS = "const blockedFontRegex = \(literal);"
            } else {
                // Language is system default -> resolve dynamically once per frame
                let forZH = Self.precompiledFontRegexLiteral(excludeZH: true, excludeJA: false, excludeKO: false)
                let forJA = Self.precompiledFontRegexLiteral(excludeZH: false, excludeJA: true, excludeKO: false)
                let forKO = Self.precompiledFontRegexLiteral(excludeZH: false, excludeJA: false, excludeKO: true)
                let forOther = Self.precompiledFontRegexLiteral(excludeZH: false, excludeJA: false, excludeKO: false)
                regexInitJS = """
                const primaryLang = (navigator.language || 'en').toLowerCase();
                const blockedFontRegex = primaryLang.startsWith('zh') ? \(forZH)
                    : (primaryLang.startsWith('ja') ? \(forJA)
                    : (primaryLang.startsWith('ko') ? \(forKO) : \(forOther)));
                """
            }

            sections.append("""
            // 5. System Font Isolation (precompiled regex literal + fast-path setProperty)
            {
                \(regexInitJS)
                const fontListCache = new Map();
                let lastFontListIn = '';
                let lastFontListOut = '';
                const sanitizeFontList = (fontListStr) => {
                    if (typeof fontListStr !== 'string' || !fontListStr) return fontListStr;
                    if (fontListStr === lastFontListIn) return lastFontListOut;
                    const cached = fontListCache.get(fontListStr);
                    if (cached !== undefined) {
                        lastFontListIn = fontListStr;
                        lastFontListOut = cached;
                        return cached;
                    }
                    if (!blockedFontRegex.test(fontListStr)) {
                        if (fontListCache.size > 256) fontListCache.clear();
                        fontListCache.set(fontListStr, fontListStr);
                        lastFontListIn = fontListStr;
                        lastFontListOut = fontListStr;
                        return fontListStr;
                    }
                    const parts = fontListStr.split(',');
                    const filtered = [];
                    for (let i = 0; i < parts.length; i++) {
                        const part = parts[i].trim();
                        if (part && !blockedFontRegex.test(part)) {
                            filtered.push(part);
                        }
                    }
                    const result = filtered.length > 0 ? filtered.join(', ') : 'sans-serif';
                    if (fontListCache.size > 256) fontListCache.clear();
                    fontListCache.set(fontListStr, result);
                    lastFontListIn = fontListStr;
                    lastFontListOut = result;
                    return result;
                };

                const canvasFontCache = new Map();
                let lastCanvasFontIn = '';
                let lastCanvasFontOut = '';
                const canvasFontPattern = /^(.+?\\d+(?:\\.\\d+)?(?:px|pt|em|rem|ex|ch|vw|vh|vmin|vmax|%)\\s*(?:\\/\\s*[\\d.]+(?:px|pt|em|rem|%)?\\s*)?)(.+)$/i;
                const sanitizeCanvasFont = (fontStr) => {
                    if (typeof fontStr !== 'string' || !fontStr) return fontStr;
                    if (fontStr === lastCanvasFontIn) return lastCanvasFontOut;
                    const cached = canvasFontCache.get(fontStr);
                    if (cached !== undefined) {
                        lastCanvasFontIn = fontStr;
                        lastCanvasFontOut = cached;
                        return cached;
                    }
                    if (!blockedFontRegex.test(fontStr)) {
                        if (canvasFontCache.size > 256) canvasFontCache.clear();
                        canvasFontCache.set(fontStr, fontStr);
                        lastCanvasFontIn = fontStr;
                        lastCanvasFontOut = fontStr;
                        return fontStr;
                    }
                    const match = canvasFontPattern.exec(fontStr);
                    const result = match ? match[1] + sanitizeFontList(match[2]) : fontStr;
                    if (canvasFontCache.size > 256) canvasFontCache.clear();
                    canvasFontCache.set(fontStr, result);
                    lastCanvasFontIn = fontStr;
                    lastCanvasFontOut = result;
                    return result;
                };

                if (window.CanvasRenderingContext2D) {
                    const desc = Object.getOwnPropertyDescriptor(CanvasRenderingContext2D.prototype, 'font');
                    if (desc && desc.set && desc.get) {
                        Object.defineProperty(CanvasRenderingContext2D.prototype, 'font', {
                            get: desc.get,
                            set: markNative(function(val) { return desc.set.call(this, sanitizeCanvasFont(val)); }, 'set font'),
                            configurable: true
                        });
                    }
                }

                if (window.CSSStyleDeclaration) {
                    const ffDesc = Object.getOwnPropertyDescriptor(CSSStyleDeclaration.prototype, 'fontFamily');
                    if (ffDesc && ffDesc.set && ffDesc.get) {
                        Object.defineProperty(CSSStyleDeclaration.prototype, 'fontFamily', {
                            get: ffDesc.get,
                            set: markNative(function(val) { return ffDesc.set.call(this, sanitizeFontList(val)); }, 'set fontFamily'),
                            configurable: true
                        });
                    }
                    // Do NOT wrap `CSSStyleDeclaration.prototype.setProperty`. Any JS wrapper here
                    // destroys JSC inline caches and forces every React/jQuery/Vue style write through a
                    // JS call (TodoMVC-jQuery was ~1.75x slower than Chrome with the previous wrap).
                    // `style.fontFamily = ...` still goes through the setter above; frameworks that only
                    // call setProperty('font-family', ...) are rare compared to the global tax.
                }

                if (document.fonts && document.fonts.check) {
                    const origCheck = document.fonts.check.bind(document.fonts);
                    document.fonts.check = markNative(function(font, text) {
                        if (typeof font === 'string' && blockedFontRegex.test(font)) return false;
                        return origCheck(font, text);
                    }, 'check');
                }
            }
            """)
        }

        if preventWebRTCLeak {
            sections.append("""
            // 6. WebRTC IP Leak Prevention
            {
                const stripSDP = (sdp) => {
                    if (typeof sdp !== 'string') return sdp;
                    return sdp.split(/\\r?\\n/).filter((line) => !line.startsWith('a=candidate:')).join('\\r\\n');
                };

                const sanitizeDescription = (desc) => {
                    if (!desc || typeof desc.sdp !== 'string') return desc;
                    const sanitizedSdp = stripSDP(desc.sdp);
                    if (sanitizedSdp === desc.sdp) return desc;
                    try {
                        if (typeof window.RTCSessionDescription === 'function') {
                            return new window.RTCSessionDescription({ type: desc.type, sdp: sanitizedSdp });
                        }
                    } catch (_) {}
                    return { type: desc.type, sdp: sanitizedSdp };
                };

                const wrapPeerConnection = (OrigPC) => {
                    if (!OrigPC) return OrigPC;
                    const isBlockedCandidate = (candidate) => {
                        if (!candidate || typeof candidate.candidate !== 'string') return false;
                        const s = candidate.candidate;
                        return s.indexOf(' typ host') !== -1 ||
                            s.indexOf(' typ srflx') !== -1 ||
                            s.indexOf(' typ prflx') !== -1 ||
                            s.indexOf('.local') !== -1;
                    };
                    const WrappedPC = markNative(function(configuration, constraints) {
                        const safeConfig = configuration ? Object.assign({}, configuration) : {};
                        safeConfig.iceServers = [];
                        const pc = new OrigPC(safeConfig, constraints);

                        const wrapSDPMethod = (methodName) => {
                            const orig = pc[methodName] ? pc[methodName].bind(pc) : null;
                            if (!orig) return;
                            pc[methodName] = markNative(function() {
                                const res = orig.apply(pc, arguments);
                                if (res && typeof res.then === 'function') {
                                    return res.then((desc) => sanitizeDescription(desc));
                                }
                                return res;
                            }, methodName);
                        };
                        wrapSDPMethod('createOffer');
                        wrapSDPMethod('createAnswer');

                        ['localDescription', 'currentLocalDescription', 'pendingLocalDescription'].forEach((prop) => {
                            const desc = Object.getOwnPropertyDescriptor(OrigPC.prototype, prop);
                            if (desc && typeof desc.get === 'function') {
                                defineReadOnly(pc, prop, function() {
                                    return sanitizeDescription(desc.get.call(pc));
                                });
                            }
                        });

                        const origAddEventListener = pc.addEventListener.bind(pc);
                        const origRemoveEventListener = pc.removeEventListener.bind(pc);
                        const listenerMap = new WeakMap();
                        pc.addEventListener = markNative(function(type, listener, options) {
                            if (type === 'icecandidate' && typeof listener === 'function') {
                                const wrapped = function(ev) {
                                    if (ev && ev.candidate && isBlockedCandidate(ev.candidate)) {
                                        return;
                                    }
                                    return listener.call(this, ev);
                                };
                                listenerMap.set(listener, wrapped);
                                return origAddEventListener(type, wrapped, options);
                            }
                            return origAddEventListener(type, listener, options);
                        }, 'addEventListener');
                        pc.removeEventListener = markNative(function(type, listener, options) {
                            if (type === 'icecandidate' && typeof listener === 'function') {
                                const wrapped = listenerMap.get(listener);
                                if (wrapped) {
                                    listenerMap.delete(listener);
                                    return origRemoveEventListener(type, wrapped, options);
                                }
                            }
                            return origRemoveEventListener(type, listener, options);
                        }, 'removeEventListener');

                        let currentOnIceCandidate = null;
                        let currentWrappedHandler = null;
                        Object.defineProperty(pc, 'onicecandidate', {
                            enumerable: true,
                            configurable: true,
                            get() { return currentOnIceCandidate; },
                            set(fn) {
                                if (currentWrappedHandler) {
                                    origRemoveEventListener('icecandidate', currentWrappedHandler);
                                    currentWrappedHandler = null;
                                }
                                currentOnIceCandidate = typeof fn === 'function' ? fn : null;
                                if (currentOnIceCandidate) {
                                    const handler = currentOnIceCandidate;
                                    currentWrappedHandler = (ev) => {
                                        if (ev && ev.candidate && isBlockedCandidate(ev.candidate)) return;
                                        handler.call(pc, ev);
                                    };
                                    origAddEventListener('icecandidate', currentWrappedHandler);
                                }
                            }
                        });

                        return pc;
                    }, OrigPC.name || 'RTCPeerConnection');
                    WrappedPC.prototype = OrigPC.prototype;
                    if (typeof OrigPC.generateCertificate === 'function') {
                        WrappedPC.generateCertificate = OrigPC.generateCertificate.bind(OrigPC);
                    }
                    return WrappedPC;
                };

                if (window.RTCPeerConnection) {
                    window.RTCPeerConnection = wrapPeerConnection(window.RTCPeerConnection);
                }
                if (window.webkitRTCPeerConnection) {
                    window.webkitRTCPeerConnection = wrapPeerConnection(window.webkitRTCPeerConnection);
                }
            }
            """)
        }

        sections.append("})();")
        return sections.joined(separator: "\n")
    }
}
