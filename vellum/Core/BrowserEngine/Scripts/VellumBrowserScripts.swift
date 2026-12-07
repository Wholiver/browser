import Foundation

enum VellumBrowserScripts {
    private static let cachedUserScripts: [BrowserUserScript] = {
        var scripts = [
            BrowserUserScript(
                name: "vellum-bridge",
                source: bridgeScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ),
            BrowserUserScript(
                name: "vellum-navigation",
                source: navigationAndMediaScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        ]

        if let passkeyBridgeScript = loadResourceScript(named: "passkey-bridge") {
            scripts.append(
                BrowserUserScript(
                    name: "vellum-passkey-bridge",
                    source: passkeyBridgeScript,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false
                )
            )
        }

        if let passwordManagerScript = loadResourceScript(named: "password-manager") {
            scripts.append(
                BrowserUserScript(
                    name: "vellum-password-manager",
                    source: passwordManagerScript,
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true
                )
            )
        }

        return scripts
    }()

    static func userScripts() -> [BrowserUserScript] {
        cachedUserScripts
    }

    private static func loadResourceScript(named name: String) -> String? {
        guard let scriptURL = Bundle.main.url(forResource: name, withExtension: "js"),
              let script = try? String(contentsOf: scriptURL, encoding: .utf8)
        else {
            return nil
        }
        return script
    }

    private static let bridgeScript = """
    (function () {
        if (window.__vellumBridge && typeof window.__vellumBridge.postMessage === 'function') {
            return;
        }

        try {
            Object.defineProperty(window, '__vellumBridge', {
                enumerable: false,
                configurable: true,
                value: Object.freeze({
                    postMessage: function(name, payload) {
                        try {
                            if (typeof window.__vellumNativePost === 'function') {
                                window.__vellumNativePost(JSON.stringify({ name: name, body: payload }));
                                return true;
                            }
                        } catch (error) {}
                        return false;
                    }
                })
            });
        } catch (error) {}
    })();
    """

    private static let navigationAndMediaScript = """
    (function () {
        let lastHref = location.href;
        let lastTitle = document.title;

        function post(name, payload) {
            try {
                window.__vellumBridge && window.__vellumBridge.postMessage(name, payload);
            } catch (error) {}
        }

        function extractFaviconHref() {
            try {
                const links = document.querySelectorAll('link[rel~="icon"], link[rel="shortcut icon"], link[rel="apple-touch-icon"]');
                let bestHref = null;
                let bestScore = -1;
                for (let i = 0; i < links.length; i++) {
                    const link = links[i];
                    const href = link.href;
                    if (!href || !/^https?:/i.test(href)) continue;
                    const rel = (link.rel || '').toLowerCase();
                    let score = rel.includes('apple-touch-icon') ? 60 : 50;
                    const sizes = link.getAttribute('sizes') || '';
                    const m = sizes.match(/(\\d+)x(\\d+)/i);
                    if (m) {
                        const sz = parseInt(m[1], 10) || 0;
                        score = sz >= 32 && sz <= 128 ? 200 + sz : (sz > 128 ? 150 - Math.min(sz - 128, 100) : sz);
                    } else if (href.toLowerCase().endsWith('.svg')) {
                        score = 260;
                    }
                    if (score > bestScore) {
                        bestScore = score;
                        bestHref = href;
                    }
                }
                return bestHref;
            } catch (_) {
                return null;
            }
        }

        let cachedFaviconHref = null;
        let notifyTimer = null;
        let pendingForce = false;

        setTimeout(() => {
            const found = extractFaviconHref();
            if (found && found !== cachedFaviconHref) {
                cachedFaviconHref = found;
                notifyChange(true);
            }
        }, 0);

        function flushNotify() {
            notifyTimer = null;
            const force = pendingForce;
            pendingForce = false;
            if (force || location.href !== lastHref || document.title !== lastTitle) {
                lastHref = location.href;
                lastTitle = document.title;
                const payload = cachedFaviconHref
                    ? { href: lastHref, title: lastTitle, favicon: cachedFaviconHref }
                    : { href: lastHref, title: lastTitle };
                post('listener', payload);
            }
        }

        function notifyChange(force = false) {
            if (force) pendingForce = true;
            if (notifyTimer !== null) return;
            notifyTimer = setTimeout(flushNotify, 50);
        }

        const titleObserver = new MutationObserver(() => notifyChange());
        function observeTitleElement(el) {
            titleObserver.observe(el, { childList: true });
        }
        const titleElement = document.querySelector('title');
        if (titleElement) {
            observeTitleElement(titleElement);
        } else if (document.head) {
            const headObserver = new MutationObserver(() => {
                const el = document.querySelector('title');
                if (el) {
                    observeTitleElement(el);
                    headObserver.disconnect();
                    notifyChange();
                }
            });
            headObserver.observe(document.head, { childList: true });
        }

        window.addEventListener('popstate', () => notifyChange(true));
        window.addEventListener('hashchange', () => notifyChange(true));
        const origPushState = history.pushState;
        history.pushState = function() {
            const ret = origPushState.apply(this, arguments);
            notifyChange(true);
            return ret;
        };
        const origReplaceState = history.replaceState;
        history.replaceState = function() {
            const ret = origReplaceState.apply(this, arguments);
            notifyChange(true);
            return ret;
        };
        flushNotify();

        let lastHoveredHref = '';
        let hoverClearTimer = null;
        function postHover(url) {
            const next = url || '';
            if (next) {
                if (hoverClearTimer) {
                    clearTimeout(hoverClearTimer);
                    hoverClearTimer = null;
                }
                if (next === lastHoveredHref) return;
                lastHoveredHref = next;
                post('linkHover', next);
            } else {
                if (!lastHoveredHref || hoverClearTimer) return;
                hoverClearTimer = setTimeout(() => {
                    hoverClearTimer = null;
                    if (lastHoveredHref !== '') {
                        lastHoveredHref = '';
                        post('linkHover', '');
                    }
                }, 80);
            }
        }

        function onMouseOver(event) {
            const target = event.target;
            if (!target || target.nodeType !== 1) return;
            if (target === document.body || target === document.documentElement) {
                if (lastHoveredHref) postHover('');
                return;
            }
            const anchor = target.tagName === 'A' && target.hasAttribute('href')
                ? target
                : (target.closest ? target.closest('a[href]') : null);
            const href = anchor ? anchor.href : '';
            if (href || lastHoveredHref) {
                postHover(href);
            }
        }

        function onMouseOut(event) {
            if (!lastHoveredHref) return;
            const related = event.relatedTarget;
            if (!related || !event.currentTarget.contains(related)) {
                postHover("");
            }
        }

        document.addEventListener('mouseover', onMouseOver, { capture: true, passive: true });
        document.addEventListener('mouseout', onMouseOut, { capture: true, passive: true });
    })();

    (function () {
        if (window.__vellumMediaInstalled) {
            return;
        }
        try {
            Object.defineProperty(window, '__vellumMediaInstalled', {
                value: true,
                enumerable: false,
                configurable: true
            });
        } catch (_) {}

        function post(payload) {
            try {
                window.__vellumBridge && window.__vellumBridge.postMessage('mediaEvent', JSON.stringify(payload));
            } catch (error) {}
        }

        const NEXT_SELECTOR = '.ytp-next-button, button[aria-label*="Next" i], button[title*="Next" i], [data-testid="control-button-skip-forward"]';
        const PREV_SELECTOR = '.ytp-prev-button, button[aria-label*="Previous" i], button[title*="Previous" i], [data-testid="control-button-skip-backward"]';

        function findNextButton() {
            return document.querySelector(NEXT_SELECTOR);
        }

        function findPrevButton() {
            return document.querySelector(PREV_SELECTOR);
        }

        let lastCapsKey = '';
        function caps() {
            const hasNext = !!findNextButton();
            const hasPrevious = !!findPrevButton();
            const key = hasNext + ':' + hasPrevious;
            if (key === lastCapsKey) return;
            lastCapsKey = key;
            post({
                type: 'caps',
                hasNext: hasNext,
                hasPrevious: hasPrevious
            });
        }

        const isVideoElement = (element) =>
            !!element && element.tagName === 'VIDEO' && element.videoWidth > 0 && element.videoHeight > 0;

        const stateFrom = (element) => ({
            type: 'state',
            wasPlayed: element && element.__vellumWasPlayed,
            state: element && !element.paused ? 'playing' : 'paused',
            volume: element ? (element.muted ? 0 : element.volume) : undefined,
            title: document.title,
            hasVideo: isVideoElement(element),
            videoWidth: isVideoElement(element) ? element.videoWidth : undefined,
            videoHeight: isVideoElement(element) ? element.videoHeight : undefined
        });

        const trackedMediaElements = new Set();
        let removalObserver = null;
        let removalCheckScheduled = false;

        function stopRemovalObserver() {
            if (removalObserver) {
                removalObserver.disconnect();
                removalObserver = null;
            }
        }

        function checkRemovedMedia() {
            removalCheckScheduled = false;
            if (trackedMediaElements.size === 0) {
                stopRemovalObserver();
                return;
            }
            for (const element of trackedMediaElements) {
                if (!element.isConnected) {
                    trackedMediaElements.delete(element);
                    post({ type: 'removed' });
                }
            }
            if (trackedMediaElements.size === 0) {
                stopRemovalObserver();
            }
        }

        function ensureRemovalObserver() {
            if (removalObserver || trackedMediaElements.size === 0 || !document.documentElement) return;
            removalObserver = new MutationObserver(() => {
                if (removalCheckScheduled) return;
                removalCheckScheduled = true;
                setTimeout(checkRemovedMedia, 250);
            });
            removalObserver.observe(document.documentElement, { childList: true, subtree: true });
        }

        function attach(element) {
            if (!element || element.__vellumAttached) return;
            element.__vellumAttached = true;
            trackedMediaElements.add(element);
            ensureRemovalObserver();
            const update = () => post(stateFrom(element));
            element.addEventListener('play', () => {
                element.__vellumWasPlayed = true;
                update();
                caps();
            });
            element.addEventListener('pause', update);
            element.addEventListener('ended', () => post({ type: 'ended' }));
            element.addEventListener('loadedmetadata', update);
            element.addEventListener('resize', update);
            element.addEventListener('volumechange', () =>
                post({ type: 'volume', volume: element.muted ? 0 : element.volume })
            );
            if (!element.paused) {
                element.__vellumWasPlayed = true;
                update();
                caps();
            }
        }

        // Lazy event-capture discovery: zero DOM-wide MutationObserver cost on pages without media
        function onCapturedMediaEvent(event) {
            const target = event.target;
            if (!target || (target.tagName !== 'VIDEO' && target.tagName !== 'AUDIO')) return;
            const wasAttached = !!target.__vellumAttached;
            attach(target);
            if (!wasAttached && event.type === 'play') {
                target.__vellumWasPlayed = true;
                post(stateFrom(target));
                caps();
            }
        }

        document.addEventListener('play', onCapturedMediaEvent, true);
        document.addEventListener('loadedmetadata', onCapturedMediaEvent, true);

        // One-time initial check for already-present media elements
        const initialMedia = document.querySelectorAll('video, audio');
        if (initialMedia.length > 0) {
            initialMedia.forEach(attach);
            caps();
        }

        const vellumMediaAPI = {
            active: null,
            _pick() {
                const elements = Array.from(document.querySelectorAll('video, audio'));
                const playing = elements.find((element) => !element.paused);
                this.active = playing || elements[0] || null;
                return this.active;
            },
            play() {
                try { (this._pick() || {}).play(); return true; } catch (error) { return false; }
            },
            pause() {
                try {
                    document.querySelectorAll('video, audio').forEach((el) => {
                        if (!el.paused) el.pause();
                    });
                    return true;
                } catch (error) {
                    return false;
                }
            },
            toggle() {
                const element = this._pick();
                if (!element) return false;
                if (element.paused) {
                    element.play();
                } else {
                    element.pause();
                }
                return true;
            },
            setVolume(value) {
                const element = this._pick();
                if (!element) return false;
                element.muted = false;
                element.volume = Math.max(0, Math.min(1, value));
                post({ type: 'volume', volume: element.volume });
                return true;
            },
            deltaVolume(delta) {
                const element = this._pick();
                if (!element) return false;
                element.muted = false;
                element.volume = Math.max(0, Math.min(1, (element.volume || 0) + delta));
                post({ type: 'volume', volume: element.volume });
                return true;
            },
            next() {
                const element = findNextButton();
                if (!element) return false;
                element.click();
                caps();
                return true;
            },
            previous() {
                const element = findPrevButton();
                if (!element) return false;
                element.click();
                caps();
                return true;
            },
            title() {
                return document.title;
            },
            videoInfo() {
                const videos = Array.from(document.querySelectorAll('video'));
                const playing = videos.find((el) => !el.paused && el.videoWidth > 0 && el.videoHeight > 0);
                const video = playing || videos.find((el) => el.videoWidth > 0 && el.videoHeight > 0);
                if (!video) return null;
                const r = video.getBoundingClientRect();
                const vw = window.innerWidth;
                const vh = window.innerHeight;
                const left = Math.max(0, r.left);
                const top = Math.max(0, r.top);
                const right = Math.min(vw, r.right);
                const bottom = Math.min(vh, r.bottom);
                const visibleWidth = right - left;
                const visibleHeight = bottom - top;
                return {
                    hasRect: visibleWidth >= 20 && visibleHeight >= 20,
                    x: left,
                    y: top,
                    width: Math.max(0, visibleWidth),
                    height: Math.max(0, visibleHeight),
                    videoWidth: video.videoWidth,
                    videoHeight: video.videoHeight
                };
            },
            captureFrame(maxWidth = 360) {
                try {
                    const videos = Array.from(document.querySelectorAll('video'));
                    const playing = videos.find((el) => !el.paused && el.videoWidth > 0 && el.videoHeight > 0);
                    const video = playing || videos.find((el) => el.videoWidth > 0 && el.videoHeight > 0);
                    if (!video) return null;
                    const aspect = video.videoHeight / video.videoWidth;
                    const w = Math.min(maxWidth, video.videoWidth);
                    const h = Math.max(1, Math.round(w * aspect));
                    if (!this._pipCanvas) {
                        this._pipCanvas = document.createElement('canvas');
                    }
                    const canvas = this._pipCanvas;
                    if (canvas.width !== w || canvas.height !== h) {
                        canvas.width = w;
                        canvas.height = h;
                    }
                    const ctx = canvas.getContext('2d');
                    if (!ctx) return null;
                    ctx.drawImage(video, 0, 0, w, h);
                    return canvas.toDataURL('image/jpeg', 0.72);
                } catch (error) {
                    return null;
                }
            }
        };
        try {
            Object.defineProperty(window, '__vellumMedia', {
                value: vellumMediaAPI,
                enumerable: false,
                configurable: true
            });
        } catch (_) {}

        const extractThemeColorFn = function() {
            try {
                function parseColor(raw) {
                    if (!raw || raw === 'transparent') return null;
                    const m = raw.match(/^rgba?\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)(?:\\s*,\\s*([0-9.]+))?\\s*\\)$/i);
                    if (m) {
                        const a = m[4] !== undefined ? parseFloat(m[4]) : 1;
                        if (isNaN(a) || a < 0.1) return null;
                        return { r: parseInt(m[1], 10), g: parseInt(m[2], 10), b: parseInt(m[3], 10) };
                    }
                    const c = document.createElement('canvas');
                    c.width = 1;
                    c.height = 1;
                    const ctx = c.getContext('2d');
                    if (!ctx) return null;
                    ctx.clearRect(0, 0, 1, 1);
                    ctx.fillStyle = 'rgba(0,0,0,0)';
                    ctx.fillStyle = raw;
                    ctx.fillRect(0, 0, 1, 1);
                    const d = ctx.getImageData(0, 0, 1, 1).data;
                    if (d[3] < 25) return null;
                    return { r: d[0], g: d[1], b: d[2] };
                }

                const metas = document.querySelectorAll('meta[name="theme-color"]');
                for (let i = 0; i < metas.length; i++) {
                    const meta = metas[i];
                    const media = meta.getAttribute('media');
                    if (media && window.matchMedia && !window.matchMedia(media).matches) continue;
                    const parsed = parseColor((meta.getAttribute('content') || '').trim());
                    if (parsed) return parsed;
                }

                const header = document.querySelector('header');
                if (header) {
                    const rect = header.getBoundingClientRect();
                    if (rect.height > 0 && rect.top <= 40) {
                        const parsed = parseColor(getComputedStyle(header).backgroundColor);
                        if (parsed) return parsed;
                    }
                }

                if (document.elementFromPoint && window.innerWidth > 0) {
                    let node = document.elementFromPoint(Math.floor(window.innerWidth / 2), 8);
                    let depth = 0;
                    while (node && node.nodeType === 1 && depth < 6) {
                        const parsed = parseColor(getComputedStyle(node).backgroundColor);
                        if (parsed) return parsed;
                        node = node.parentElement;
                        depth++;
                    }
                }

                if (document.body) {
                    const parsed = parseColor(getComputedStyle(document.body).backgroundColor);
                    if (parsed) return parsed;
                }
                if (document.documentElement) {
                    const parsed = parseColor(getComputedStyle(document.documentElement).backgroundColor);
                    if (parsed) return parsed;
                }
                return null;
            } catch (_) {
                return null;
            }
        };
        try {
            Object.defineProperty(window, '__vellumExtractThemeColor', {
                value: extractThemeColorFn,
                enumerable: false,
                configurable: true
            });
        } catch (_) {}

        const postThemeColorFn = function () {
            try {
                const c = window.__vellumExtractThemeColor ? window.__vellumExtractThemeColor() : null;
                if (c && window.__vellumBridge && typeof window.__vellumBridge.postMessage === 'function') {
                    window.__vellumBridge.postMessage('themeColor', c);
                }
            } catch (_) {}
        };
        try {
            Object.defineProperty(window, '__vellumPostThemeColor', {
                value: postThemeColorFn,
                enumerable: false,
                configurable: true
            });
        } catch (_) {}

        post({ type: 'ready', title: document.title });
    })();
    """
}
