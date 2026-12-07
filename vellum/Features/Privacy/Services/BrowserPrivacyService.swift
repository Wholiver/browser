import Foundation

// swiftlint:disable type_body_length function_body_length
struct FingerprintingProtectionProfile: Equatable {
    let hardwareConcurrency: Int
    let deviceMemory: Int
    let maxTouchPoints: Int
    let webdriver: Bool
    let platform: String
    let vendor: String
    let language: String
    let languages: [String]
    let screenWidth: Int
    let screenHeight: Int
    let availWidth: Int
    let availHeight: Int
    let colorDepth: Int
    let pixelDepth: Int
    let devicePixelRatio: Double
    let webGLVendor: String
    let webGLRenderer: String
    let webGLRendererName: String
    let webGLVersion: String
    let webGLShadingLanguageVersion: String
    let canvasShift: Int
    let audioNoise: Double
    let audioBucketSize: Int
    let mediaDeviceKinds: [String]

    static let balanced = FingerprintingProtectionProfile(
        hardwareConcurrency: 8,
        deviceMemory: 8,
        maxTouchPoints: 0,
        webdriver: false,
        platform: "MacIntel",
        vendor: "Google Inc.",
        language: "en-US",
        languages: ["en-US", "en"],
        screenWidth: 1440,
        screenHeight: 900,
        availWidth: 1440,
        availHeight: 877,
        colorDepth: 24,
        pixelDepth: 24,
        devicePixelRatio: 2,
        webGLVendor: "Google Inc. (Apple)",
        webGLRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple GPU, Unspecified Version)",
        webGLRendererName: "WebGL",
        webGLVersion: "WebGL 1.0 (OpenGL ES 2.0 Chromium)",
        webGLShadingLanguageVersion: "WebGL GLSL ES 1.0 (OpenGL ES GLSL ES 1.0 Chromium)",
        canvasShift: 1,
        audioNoise: 0.000_015_258_789_062_5,
        audioBucketSize: 64,
        mediaDeviceKinds: ["audioinput", "audiooutput", "videoinput"]
    )

    func scriptSource() -> String {
        let profileObject: [String: Any] = [
            "audioBucketSize": audioBucketSize,
            "audioNoise": audioNoise,
            "availHeight": availHeight,
            "availWidth": availWidth,
            "canvasShift": canvasShift,
            "colorDepth": colorDepth,
            "deviceMemory": deviceMemory,
            "devicePixelRatio": devicePixelRatio,
            "hardwareConcurrency": hardwareConcurrency,
            "language": language,
            "languages": languages,
            "maxTouchPoints": maxTouchPoints,
            "mediaDeviceKinds": mediaDeviceKinds,
            "pixelDepth": pixelDepth,
            "platform": platform,
            "screenHeight": screenHeight,
            "screenWidth": screenWidth,
            "vendor": vendor,
            "webdriver": webdriver,
            "webGLRenderer": webGLRenderer,
            "webGLRendererName": webGLRendererName,
            "webGLShadingLanguageVersion": webGLShadingLanguageVersion,
            "webGLVendor": webGLVendor,
            "webGLVersion": webGLVersion
        ]

        guard JSONSerialization.isValidJSONObject(profileObject),
              let data = try? JSONSerialization.data(withJSONObject: profileObject, options: [.sortedKeys]),
              let profileJSON = String(data: data, encoding: .utf8)
        else {
            return ""
        }

        return """
        (function () {
            if (window.__vellumFingerprintingProtectionInstalled) {
                return;
            }
            try {
                Object.defineProperty(window, '__vellumFingerprintingProtectionInstalled', {
                    value: true,
                    enumerable: false,
                    configurable: true
                });
            } catch (_) {}

            const profile = \(profileJSON);

            const nativeNames = new WeakMap();
            const origFnToString = Function.prototype.toString;
            const patchedToString = function () {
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

            function markNative(fn, name) {
                if (typeof fn === 'function') {
                    nativeNames.set(fn, name);
                }
                return fn;
            }

            function defineValue(target, property, value) {
                if (!target) return;
                try {
                    const getter = markNative(function () { return value; }, 'get ' + property);
                    Object.defineProperty(target, property, {
                        configurable: true,
                        enumerable: true,
                        get: getter
                    });
                } catch (_) {}
            }

            function defineGetter(target, property, getterFn) {
                if (!target) return;
                try {
                    const getter = markNative(getterFn, 'get ' + property);
                    Object.defineProperty(target, property, {
                        configurable: true,
                        enumerable: true,
                        get: getter
                    });
                } catch (_) {}
            }

            function wrapMethod(target, property, wrapper) {
                if (!target || typeof target[property] !== 'function') return;
                const original = target[property];
                try {
                    const wrapped = markNative(wrapper(original), property);
                    Object.defineProperty(target, property, {
                        configurable: true,
                        enumerable: true,
                        writable: true,
                        value: wrapped
                    });
                } catch (_) {}
            }

            const navProto = Navigator.prototype;
            defineValue(navProto, 'hardwareConcurrency', profile.hardwareConcurrency);
            defineValue(navProto, 'deviceMemory', profile.deviceMemory);
            defineValue(navProto, 'maxTouchPoints', profile.maxTouchPoints);
            defineValue(navProto, 'webdriver', profile.webdriver);
            defineValue(navProto, 'platform', profile.platform);
            defineValue(navProto, 'vendor', profile.vendor);

            const scrProto = Screen.prototype;
            defineGetter(scrProto, 'width', function () {
                return Math.max(profile.screenWidth, window.outerWidth || 0);
            });
            defineGetter(scrProto, 'height', function () {
                return Math.max(profile.screenHeight, window.outerHeight || 0);
            });
            defineGetter(scrProto, 'availWidth', function () {
                return Math.max(profile.availWidth, window.outerWidth || 0);
            });
            defineGetter(scrProto, 'availHeight', function () {
                return Math.max(profile.availHeight, window.outerHeight || 0);
            });
            defineValue(scrProto, 'colorDepth', profile.colorDepth);
            defineValue(scrProto, 'pixelDepth', profile.pixelDepth);
            defineValue(window, 'devicePixelRatio', profile.devicePixelRatio);

            if (navigator.mediaDevices && typeof navigator.mediaDevices.enumerateDevices === 'function') {
                const mediaProto = Object.getPrototypeOf(navigator.mediaDevices) || navigator.mediaDevices;
                wrapMethod(mediaProto, 'enumerateDevices', function (original) {
                    return function () {
                        return original.apply(this, arguments).then(function (devices) {
                            if (Array.isArray(devices) && devices.some(function (d) { return !!(d && d.label); })) {
                                return devices;
                            }
                            return profile.mediaDeviceKinds.map(function (kind) {
                                return Object.freeze({
                                    deviceId: '',
                                    groupId: '',
                                    kind: kind,
                                    label: '',
                                    toJSON: function () { return { deviceId: '', groupId: '', kind: kind, label: '' }; }
                                });
                            });
                        });
                    };
                });
            }

            function canvasStrideForWidth(w) {
                return Math.max(8, Math.max(1, w % 13) * 16);
            }

            function mutatePixelData(data, w) {
                if (!data || !data.length) return;
                // Avoid poisoning blank/transparent or uniform canvases (detectable by anti-bot probes).
                let hasVisiblePixels = false;
                let hasVariance = false;
                let firstR = -1, firstG = -1, firstB = -1, firstA = -1;
                for (let i = 0; i < data.length; i += 4) {
                    const a = data[i + 3];
                    if (a > 0) {
                        hasVisiblePixels = true;
                        if (firstA === -1) {
                            firstR = data[i]; firstG = data[i + 1]; firstB = data[i + 2]; firstA = a;
                        } else if (data[i] !== firstR || data[i + 1] !== firstG || data[i + 2] !== firstB || a !== firstA) {
                            hasVariance = true;
                            break;
                        }
                    }
                }
                if (!hasVisiblePixels || !hasVariance) return;

                const stride = canvasStrideForWidth(w);
                const shift = profile.canvasShift;
                for (let i = 0; i < data.length; i += stride) {
                    if (data[i + 3] === 0) continue;
                    data[i] = data[i] > 255 - shift ? data[i] - shift : data[i] + shift;
                    if (i + 1 < data.length) {
                        data[i + 1] = data[i + 1] > 255 - shift ? data[i + 1] - shift : data[i + 1] + shift;
                    }
                }
            }

            function cloneAndSanitizeCanvas(canvas) {
                if (!canvas) return canvas;
                const w = canvas.width || 0;
                const h = canvas.height || 0;
                if (w <= 0 || h <= 0 || w * h > 262144) return canvas;
                try {
                    const clone = document.createElement('canvas');
                    clone.width = w;
                    clone.height = h;
                    const ctx = clone.getContext('2d');
                    if (!ctx) return canvas;
                    ctx.drawImage(canvas, 0, 0);
                    const img = ctx.getImageData(0, 0, w, h);
                    mutatePixelData(img.data, w);
                    ctx.putImageData(img, 0, 0);
                    return clone;
                } catch (_) {
                    return canvas;
                }
            }

            const canvasProto = window.HTMLCanvasElement && HTMLCanvasElement.prototype;
            wrapMethod(canvasProto, 'toDataURL', function (original) {
                return function () { return original.apply(cloneAndSanitizeCanvas(this), arguments); };
            });
            wrapMethod(canvasProto, 'toBlob', function (original) {
                return function () { return original.apply(cloneAndSanitizeCanvas(this), arguments); };
            });
            wrapMethod(window.CanvasRenderingContext2D && CanvasRenderingContext2D.prototype, 'getImageData', function (original) {
                return function () {
                    const result = original.apply(this, arguments);
                    const c = this && this.canvas;
                    if (!c || !result || !result.data) return result;
                    const w = c.width || 0;
                    const h = c.height || 0;
                    if (w > 0 && h > 0 && w * h <= 262144) {
                        mutatePixelData(result.data, w);
                    }
                    return result;
                };
            });

            function wrapWebGLContext(contextType, isWebGL2) {
                if (!contextType || !contextType.prototype) return;
                const versionStr = isWebGL2
                    ? 'WebGL 2.0 (OpenGL ES 3.0 Chromium)'
                    : profile.webGLVersion;
                const glslStr = isWebGL2
                    ? 'WebGL GLSL ES 3.00 (OpenGL ES GLSL ES 3.0 Chromium)'
                    : profile.webGLShadingLanguageVersion;
                wrapMethod(contextType.prototype, 'getParameter', function (original) {
                    return function (p) {
                        if (p === 37445) return profile.webGLVendor;
                        if (p === 37446) return profile.webGLRenderer;
                        if (p === 7936) return profile.webGLVendor;
                        if (p === 7937) return profile.webGLRendererName;
                        if (p === 7938) return versionStr;
                        if (p === 35724) return glslStr;
                        return original.apply(this, arguments);
                    };
                });
            }
            wrapWebGLContext(window.WebGLRenderingContext, false);
            wrapWebGLContext(window.WebGL2RenderingContext, true);

            if (window.OfflineAudioContext && window.OfflineAudioContext.prototype) {
                wrapMethod(window.OfflineAudioContext.prototype, 'startRendering', function (original) {
                    return function () {
                        return Promise.resolve(original.apply(this, arguments)).then(function (buffer) {
                            if (!buffer || typeof buffer.numberOfChannels !== 'number') return buffer;
                            const stride = Math.max(profile.audioBucketSize, 32);
                            const noise = profile.audioNoise;
                            for (let ch = 0; ch < buffer.numberOfChannels; ch += 1) {
                                try {
                                    const samples = buffer.getChannelData(ch);
                                    for (let i = 0; i < samples.length; i += stride) {
                                        samples[i] = Math.fround((samples[i] || 0) + noise);
                                    }
                                } catch (_) {}
                            }
                            return buffer;
                        });
                    };
                });
            }

            if (window.AnalyserNode && window.AnalyserNode.prototype) {
                const aProto = window.AnalyserNode.prototype;
                const sanitizeArr = function (values, isFloat) {
                    if (!values || typeof values.length !== 'number') return;
                    const stride = Math.max(profile.audioBucketSize, 16);
                    const noise = profile.audioNoise;
                    if (isFloat) {
                        for (let i = 0; i < values.length; i += stride) {
                            values[i] = Math.fround((values[i] || 0) + noise);
                        }
                    } else {
                        for (let i = 0; i < values.length; i += stride) {
                            values[i] = Math.min(255, (values[i] || 0) + 1);
                        }
                    }
                };
                wrapMethod(aProto, 'getFloatFrequencyData', function (o) { return function (a) { const r = o.apply(this, arguments); sanitizeArr(a, true); return r; }; });
                wrapMethod(aProto, 'getFloatTimeDomainData', function (o) { return function (a) { const r = o.apply(this, arguments); sanitizeArr(a, true); return r; }; });
                wrapMethod(aProto, 'getByteFrequencyData', function (o) { return function (a) { const r = o.apply(this, arguments); sanitizeArr(a, false); return r; }; });
                wrapMethod(aProto, 'getByteTimeDomainData', function (o) { return function (a) { const r = o.apply(this, arguments); sanitizeArr(a, false); return r; }; });
            }
        })();
        """
    }
}

// swiftlint:enable type_body_length function_body_length

final class BrowserPrivacyService {
    static let shared = BrowserPrivacyService()

    static func privacyScripts(for privacySettings: SpacePrivacySettings) -> [BrowserUserScript] {
        guard privacySettings.blockFingerprinting else { return [] }

        return [
            BrowserUserScript(
                name: "vellum-fingerprinting-protection",
                source: fingerprintingProtectionScriptSource(),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        ]
    }

    private static let cachedBalancedScriptSource: String = FingerprintingProtectionProfile.balanced.scriptSource()

    static func fingerprintingProtectionScriptSource() -> String {
        cachedBalancedScriptSource
    }
}
