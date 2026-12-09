(function () {
    if (window.__linoAgent && window.__linoAgent.version === 2) {
        return;
    }

    const refToEl = new Map();
    const elToRef = new WeakMap();
    let refCounter = 0;

    const INTERACTIVE_TAGS = new Set([
        'A', 'BUTTON', 'INPUT', 'TEXTAREA', 'SELECT', 'SUMMARY'
    ]);
    const INTERACTIVE_ROLES = new Set([
        'button', 'link', 'textbox', 'searchbox', 'checkbox', 'radio',
        'combobox', 'listbox', 'option', 'tab', 'menuitem', 'switch', 'slider'
    ]);
    const LANDMARK_TAGS = new Set(['H1', 'H2', 'H3']);
    const SKIP_SUBTREE_TAGS = new Set([
        'SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD', 'META', 'LINK'
    ]);
    const READ_SKIP_TAGS = new Set([
        'SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'SVG', 'NAV', 'FOOTER', 'ASIDE', 'HEADER'
    ]);
    const READ_SKIP_ROLES = new Set([
        'navigation', 'banner', 'complementary', 'contentinfo'
    ]);

    function getOrAssignRef(el) {
        const existing = elToRef.get(el);
        if (existing) {
            refToEl.set(existing, new WeakRef(el));
            return existing;
        }
        refCounter++;
        const ref = 'e' + refCounter;
        elToRef.set(el, ref);
        refToEl.set(ref, new WeakRef(el));
        return ref;
    }

    function pruneDeadRefs() {
        if (refToEl.size <= 240) return;
        for (const [ref, weak] of refToEl) {
            const el = weak.deref();
            if (!el || !el.isConnected) {
                refToEl.delete(ref);
            }
        }
    }

    function isHiddenSubtree(el) {
        if (!el || el.nodeType !== 1) return true;
        const tag = el.tagName;
        if (SKIP_SUBTREE_TAGS.has(tag)) return true;
        if (el.hidden || el.getAttribute('aria-hidden') === 'true') return true;
        if (tag === 'SVG' && !INTERACTIVE_ROLES.has((el.getAttribute('role') || '').toLowerCase())) {
            return true;
        }
        if (el.offsetParent === null && tag !== 'BODY' && tag !== 'HTML') {
            const style = window.getComputedStyle(el);
            if (!style || style.display === 'none' || style.visibility === 'hidden') {
                return true;
            }
        }
        return false;
    }

    function isCandidateVisible(el, rect) {
        if (rect.width <= 0 && rect.height <= 0) return false;
        const style = window.getComputedStyle(el);
        if (!style || style.display === 'none' || style.visibility === 'hidden') return false;
        return true;
    }

    function isInViewport(rect, vw, vh) {
        return rect.bottom >= 0 && rect.top <= vh && rect.right >= 0 && rect.left <= vw;
    }

    function cleanText(str, maxLen) {
        if (!str) return '';
        const collapsed = String(str).replace(/\s+/g, ' ').trim();
        if (maxLen && collapsed.length > maxLen) {
            return collapsed.slice(0, maxLen - 1) + '…';
        }
        return collapsed;
    }

    function shortRole(el) {
        const tag = el.tagName;
        const role = (el.getAttribute('role') || '').toLowerCase();
        if (tag === 'A' || role === 'link') return 'lnk';
        if (tag === 'BUTTON' || role === 'button' || tag === 'SUMMARY') return 'btn';
        if (tag === 'SELECT' || role === 'combobox' || role === 'listbox') return 'sel';
        if (tag === 'TEXTAREA') return 'txt';
        if (tag === 'INPUT') {
            const type = (el.getAttribute('type') || 'text').toLowerCase();
            if (type === 'checkbox') return 'chk';
            if (type === 'radio') return 'rad';
            if (type === 'submit' || type === 'button' || type === 'reset') return 'btn';
            return 'inp';
        }
        if (role === 'checkbox') return 'chk';
        if (role === 'radio') return 'rad';
        if (role === 'switch') return 'sw';
        if (role === 'tab') return 'tab';
        if (role === 'menuitem' || role === 'option') return 'mnu';
        if (role === 'textbox' || role === 'searchbox' || el.isContentEditable) return 'inp';
        if (LANDMARK_TAGS.has(tag) || role === 'heading') return 'hdg';
        if (role === 'alert') return 'alrt';
        return 'el';
    }

    function extractLabelTextWithoutControls(labelEl) {
        let out = '';
        for (let child = labelEl.firstChild; child; child = child.nextSibling) {
            if (child.nodeType === 3) {
                out += child.nodeValue || '';
            } else if (child.nodeType === 1) {
                const tag = child.tagName;
                if (tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA') continue;
                out += ' ' + (child.textContent || '');
            }
        }
        return cleanText(out, 64);
    }

    function getAccessibleName(el) {
        const ariaLabel = el.getAttribute('aria-label');
        if (ariaLabel) return cleanText(ariaLabel, 64);

        const labelledBy = el.getAttribute('aria-labelledby');
        if (labelledBy) {
            const parts = labelledBy.split(/\s+/).map(id => {
                const target = document.getElementById(id);
                return target ? target.textContent : '';
            }).filter(Boolean);
            if (parts.length) return cleanText(parts.join(' '), 64);
        }

        if (el.id) {
            try {
                const label = document.querySelector('label[for="' + CSS.escape(el.id) + '"]');
                if (label) return cleanText(label.textContent, 64);
            } catch (_) {}
        }

        const tag = el.tagName;
        if (tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA') {
            const parentLabel = el.closest && el.closest('label');
            if (parentLabel) {
                const txt = extractLabelTextWithoutControls(parentLabel);
                if (txt) return txt;
            }
        }

        const placeholder = el.getAttribute('placeholder');
        if (placeholder) return cleanText(placeholder, 64);
        const title = el.getAttribute('title');
        if (title) return cleanText(title, 64);
        const alt = el.getAttribute('alt');
        if (alt) return cleanText(alt, 64);

        if (tag === 'INPUT') {
            const type = (el.getAttribute('type') || '').toLowerCase();
            if ((type === 'submit' || type === 'button' || type === 'reset') && el.value) {
                return cleanText(el.value, 64);
            }
            if (el.name) return cleanText(el.name, 48);
        }

        return cleanText(el.textContent, 64);
    }

    function shortHref(href, name) {
        if (!href) return null;
        const trimmed = href.trim();
        if (!trimmed || trimmed === '#' || trimmed.toLowerCase().startsWith('javascript:')) {
            return null;
        }
        let formatted;
        try {
            const u = new URL(trimmed, location.href);
            if (u.origin === location.origin) {
                formatted = cleanText(u.pathname + u.search + u.hash, 44) || '/';
            } else {
                formatted = cleanText(u.href, 44);
            }
        } catch (_) {
            formatted = cleanText(trimmed, 44);
        }
        if (name && formatted === name) return null;
        return formatted;
    }

    function shouldIncludeElement(el, mode) {
        const tag = el.tagName;
        const role = (el.getAttribute('role') || '').toLowerCase();
        if (INTERACTIVE_TAGS.has(tag) || INTERACTIVE_ROLES.has(role)) {
            if (tag === 'INPUT' && (el.getAttribute('type') || '').toLowerCase() === 'hidden') return false;
            return true;
        }
        if (el.isContentEditable) return true;
        const tabIdx = el.getAttribute('tabindex');
        if (tabIdx !== null && tabIdx !== '-1') return true;
        if (LANDMARK_TAGS.has(tag) || role === 'heading' || role === 'alert') return true;
        if (mode === 'full') {
            if (tag === 'P' || tag === 'LI' || tag === 'TD' || tag === 'TH') {
                return cleanText(el.textContent, 10).length > 0;
            }
        }
        return false;
    }

    function collectElements(root, out, mode, seen) {
        if (!root) return;
        if (root.nodeType === 1 && isHiddenSubtree(root)) return;

        const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT, {
            acceptNode(el) {
                if (isHiddenSubtree(el)) return NodeFilter.FILTER_REJECT;
                return NodeFilter.FILTER_ACCEPT;
            }
        });

        let node = root.nodeType === 1 ? root : walker.nextNode();
        while (node) {
            if (!seen.has(node)) {
                seen.add(node);
                if (shouldIncludeElement(node, mode)) {
                    out.push(node);
                }
                if (node.shadowRoot) {
                    collectElements(node.shadowRoot, out, mode, seen);
                }
                if (node.tagName === 'IFRAME') {
                    try {
                        if (node.contentDocument && node.contentDocument.body) {
                            collectElements(node.contentDocument.body, out, mode, seen);
                        }
                    } catch (_) {}
                }
            }
            node = walker.nextNode();
        }
    }

    function normalizeRef(ref) {
        if (typeof ref === 'string' && ref.startsWith('@')) {
            return ref.slice(1);
        }
        return ref;
    }

    function resolveTarget(step) {
        if (step.ref) {
            const refKey = normalizeRef(step.ref);
            const weak = refToEl.get(refKey);
            const el = weak ? weak.deref() : null;
            if (el && el.isConnected) return el;
            throw new Error('REF_STALE:' + step.ref);
        }
        if (step.selector) {
            const el = document.querySelector(step.selector);
            if (el) return el;
            throw new Error('SELECTOR_NOT_FOUND:' + step.selector);
        }
        throw new Error('MISSING_TARGET');
    }

    function setNativeValue(el, value) {
        const proto = el.tagName === 'TEXTAREA'
            ? window.HTMLTextAreaElement.prototype
            : (el.tagName === 'SELECT' ? window.HTMLSelectElement.prototype : window.HTMLInputElement.prototype);
        const desc = Object.getOwnPropertyDescriptor(proto, 'value');
        if (desc && desc.set) {
            desc.set.call(el, value);
        } else {
            el.value = value;
        }
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
    }

    function waitForIdle(quietMs, timeoutMs) {
        return new Promise(resolve => {
            let done = false;
            let quietTimer = null;
            let maxTimer = null;
            const finish = () => {
                if (done) return;
                done = true;
                if (quietTimer) clearTimeout(quietTimer);
                if (maxTimer) clearTimeout(maxTimer);
                observer.disconnect();
                resolve();
            };
            const bump = () => {
                if (quietTimer) clearTimeout(quietTimer);
                quietTimer = setTimeout(finish, quietMs);
            };
            const observer = new MutationObserver(bump);
            observer.observe(document.documentElement || document.body, {
                childList: true,
                subtree: true,
                attributes: true
            });
            bump();
            maxTimer = setTimeout(finish, timeoutMs);
        });
    }

    function waitForCondition(predicate, timeoutMs) {
        return new Promise((resolve, reject) => {
            if (predicate()) return resolve();
            const start = Date.now();
            const timer = setInterval(() => {
                if (predicate()) {
                    clearInterval(timer);
                    resolve();
                } else if (Date.now() - start >= timeoutMs) {
                    clearInterval(timer);
                    reject(new Error('WAIT_TIMEOUT'));
                }
            }, 35);
        });
    }

    function snap(opts) {
        opts = opts || {};
        const viewportOnly = opts.viewport !== false;
        const mode = opts.mode || 'interactive';
        const maxNodes = opts.maxNodes || 80;

        pruneDeadRefs();

        let root = document.body || document.documentElement;
        if (opts.scope) {
            const scopeRef = normalizeRef(opts.scope);
            if (refToEl.has(scopeRef)) {
                const scoped = refToEl.get(scopeRef).deref();
                if (scoped && scoped.isConnected) root = scoped;
            } else {
                try {
                    const found = document.querySelector(opts.scope);
                    if (found) root = found;
                } catch (_) {}
            }
        }

        const candidates = [];
        if (root) {
            collectElements(root, candidates, mode, new Set());
        }

        const vw = window.innerWidth || document.documentElement.clientWidth || 1280;
        const vh = window.innerHeight || document.documentElement.clientHeight || 800;
        const nodes = [];
        let belowFoldCount = 0;

        for (let i = 0; i < candidates.length; i++) {
            const el = candidates[i];
            const rect = el.getBoundingClientRect();
            if (!isCandidateVisible(el, rect)) continue;

            if (viewportOnly && !isInViewport(rect, vw, vh)) {
                if (rect.top > vh) {
                    belowFoldCount++;
                }
                continue;
            }
            if (nodes.length >= maxNodes) {
                belowFoldCount++;
                continue;
            }

            const role = shortRole(el);
            const name = getAccessibleName(el);
            const inputType = el.tagName === 'INPUT' ? (el.getAttribute('type') || 'text').toLowerCase() : null;
            let value = null;
            if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') {
                if (inputType !== 'password') {
                    value = cleanText(el.value, 48);
                } else if (el.value) {
                    value = '***';
                }
            } else if (el.tagName === 'SELECT') {
                value = cleanText(el.value, 32);
            } else if (el.isContentEditable) {
                value = cleanText(el.textContent, 48);
            }

            const href = role === 'lnk' ? shortHref(el.getAttribute('href'), name) : null;

            // Skip empty decorative landmarks/links/buttons that carry no actionable info
            const isFormControl = role === 'inp' || role === 'txt' || role === 'sel' || role === 'chk' || role === 'rad' || role === 'sw';
            if (!isFormControl && !name && !value && !href) {
                continue;
            }

            const ref = getOrAssignRef(el);

            let options = null;
            if (el.tagName === 'SELECT' && el.options) {
                options = Array.from(el.options).slice(0, 6).map(o => cleanText(o.text || o.value, 20));
            }

            const checked = (role === 'chk' || role === 'rad' || role === 'sw')
                ? Boolean(el.checked || el.getAttribute('aria-checked') === 'true')
                : null;
            const disabled = Boolean(el.disabled || el.getAttribute('aria-disabled') === 'true');
            const expandedAttr = el.getAttribute('aria-expanded');
            const expanded = expandedAttr === null ? null : (expandedAttr === 'true');

            nodes.push({
                ref,
                role,
                name,
                type: inputType,
                value,
                checked,
                disabled,
                expanded,
                href,
                options
            });
        }

        return {
            url: location.href,
            title: document.title || '',
            width: vw,
            height: vh,
            scrollY: Math.round(window.scrollY || 0),
            scrollHeight: Math.round((document.documentElement && document.documentElement.scrollHeight) || vh),
            belowFoldCount,
            nodes
        };
    }

    async function execBatch(steps) {
        const start = performance.now();
        const startHref = location.href;
        let executed = 0;
        let lastPointer = null;

        for (let i = 0; i < steps.length; i++) {
            const step = steps[i];
            const op = step.op;
            try {
                if (op === 'wait') {
                    const timeoutMs = step.timeout_ms || 5000;
                    if (step.until === 'idle') {
                        await waitForIdle(180, timeoutMs);
                    } else if (step.until === 'selector' && step.selector) {
                        await waitForCondition(() => Boolean(document.querySelector(step.selector)), timeoutMs);
                    } else if (step.until === 'text' && step.text) {
                        await waitForCondition(() => (document.body && document.body.textContent || '').includes(step.text), timeoutMs);
                    } else {
                        await new Promise(r => setTimeout(r, Math.min(timeoutMs, step.ms || 200)));
                    }
                    executed++;
                    continue;
                }

                if (op === 'scroll') {
                    if (step.ref || step.selector) {
                        const el = resolveTarget(step);
                        el.scrollIntoView({ block: 'center', inline: 'nearest' });
                        const r = el.getBoundingClientRect();
                        lastPointer = {
                            x: Math.round(r.left + r.width * 0.5),
                            y: Math.round(r.top + r.height * 0.5),
                            op
                        };
                    } else {
                        const dy = step.dy !== undefined ? step.dy : (step.direction === 'up' ? -500 : 500);
                        const dx = step.dx || 0;
                        window.scrollBy(dx, dy);
                    }
                    executed++;
                    continue;
                }

                if (op === 'press') {
                    const target = (step.ref || step.selector) ? resolveTarget(step) : (document.activeElement || document.body);
                    const key = step.key || 'Enter';
                    const init = { key, code: key, bubbles: true, cancelable: true };
                    target.dispatchEvent(new KeyboardEvent('keydown', init));
                    target.dispatchEvent(new KeyboardEvent('keypress', init));
                    target.dispatchEvent(new KeyboardEvent('keyup', init));
                    if (key === 'Enter' && target.form) {
                        if (typeof target.form.requestSubmit === 'function') {
                            target.form.requestSubmit();
                        } else {
                            target.form.submit();
                        }
                    }
                    executed++;
                    continue;
                }

                const el = resolveTarget(step);
                el.scrollIntoView({ block: 'center', inline: 'nearest' });
                const elRect = el.getBoundingClientRect();
                lastPointer = {
                    x: Math.round(elRect.left + elRect.width * 0.5),
                    y: Math.round(elRect.top + elRect.height * 0.5),
                    op
                };

                if (op === 'click') {
                    el.focus && el.focus({ preventScroll: true });
                    el.click();
                } else if (op === 'dblclick') {
                    el.focus && el.focus({ preventScroll: true });
                    el.dispatchEvent(new MouseEvent('dblclick', { bubbles: true, cancelable: true }));
                } else if (op === 'hover') {
                    el.dispatchEvent(new MouseEvent('mouseover', { bubbles: true }));
                    el.dispatchEvent(new MouseEvent('mouseenter', { bubbles: true }));
                } else if (op === 'fill') {
                    el.focus && el.focus({ preventScroll: true });
                    if (el.isContentEditable) {
                        el.textContent = step.text || '';
                        el.dispatchEvent(new Event('input', { bubbles: true }));
                    } else {
                        setNativeValue(el, step.text || '');
                    }
                } else if (op === 'type') {
                    el.focus && el.focus({ preventScroll: true });
                    const nextVal = (el.value || '') + (step.text || '');
                    setNativeValue(el, nextVal);
                } else if (op === 'select') {
                    el.focus && el.focus({ preventScroll: true });
                    const val = step.value !== undefined ? step.value : step.text;
                    let matched = false;
                    if (el.options) {
                        for (const opt of el.options) {
                            if (opt.value === val || cleanText(opt.text, 64) === val) {
                                el.value = opt.value;
                                matched = true;
                                break;
                            }
                        }
                    }
                    if (!matched && val !== undefined) el.value = val;
                    el.dispatchEvent(new Event('change', { bubbles: true }));
                } else if (op === 'check') {
                    const desired = step.checked !== undefined ? Boolean(step.checked) : true;
                    if (Boolean(el.checked) !== desired) {
                        el.click();
                    }
                } else {
                    throw new Error('UNKNOWN_OP:' + op);
                }

                executed++;
            } catch (err) {
                return {
                    ok: false,
                    executed,
                    elapsedMs: Math.round(performance.now() - start),
                    failedStep: i,
                    error: String(err && err.message ? err.message : err),
                    urlChanged: location.href !== startHref
                };
            }
        }

        return {
            ok: true,
            executed,
            elapsedMs: Math.round(performance.now() - start),
            urlChanged: location.href !== startHref,
            lastPointer
        };
    }

    async function execAndSnap(steps, snapOpts) {
        snapOpts = snapOpts || {};
        const batch = await execBatch(steps);
        if (snapOpts.returnMode === 'none') {
            return { batch, snap: null };
        }
        if (!batch.ok) {
            if (batch.error && batch.error.indexOf('REF_STALE:') === 0) {
                return { batch, snap: snap(snapOpts) };
            }
            return { batch, snap: null };
        }
        // Let microtasks / reactive UI updates flush before snap (avoid rAF which stalls in offscreen WKWebView)
        await new Promise(resolve => setTimeout(resolve, 16));
        return { batch, snap: snap(snapOpts) };
    }

    function read(opts) {
        opts = opts || {};
        const maxChars = opts.maxChars || 4000;
        const offset = Math.max(0, opts.offset || 0);
        const includeLinks = Boolean(opts.includeLinks);

        const container =
            document.querySelector('article') ||
            document.querySelector('main') ||
            document.querySelector('[role="main"]') ||
            document.body;

        if (!container) {
            return {
                url: location.href,
                title: document.title || '',
                text: '',
                totalChars: 0,
                offset: 0,
                nextOffset: 0,
                truncated: false
            };
        }

        const lines = [];
        let lastLine = '';

        function pushLine(line) {
            if (!line) {
                if (lines.length && lines[lines.length - 1] !== '') {
                    lines.push('');
                }
                return;
            }
            if (line === lastLine) return;
            lastLine = line;
            lines.push(line);
        }

        function walk(node) {
            if (!node) return;
            if (node.nodeType === 3) {
                const t = cleanText(node.nodeValue);
                if (t) pushLine(t);
                return;
            }
            if (node.nodeType !== 1) return;
            const tag = node.tagName;
            if (READ_SKIP_TAGS.has(tag) || node.hidden || node.getAttribute('aria-hidden') === 'true') return;
            const role = (node.getAttribute('role') || '').toLowerCase();
            if (READ_SKIP_ROLES.has(role)) return;

            if (node.offsetParent === null && tag !== 'BODY' && tag !== 'HTML') {
                const style = window.getComputedStyle(node);
                if (style && (style.display === 'none' || style.visibility === 'hidden')) return;
            }

            if (/^H[1-4]$/.test(tag)) {
                const level = '#'.repeat(Number(tag[1]));
                const t = cleanText(node.textContent);
                if (t) pushLine('\n' + level + ' ' + t + '\n');
                return;
            }
            if (tag === 'LI') {
                const t = cleanText(node.textContent);
                if (t) pushLine('- ' + t);
                return;
            }
            if (tag === 'PRE' || tag === 'CODE') {
                const t = (node.textContent || '').trim();
                if (t) pushLine('```\n' + t + '\n```');
                return;
            }
            if (tag === 'A' && includeLinks && node.getAttribute('href')) {
                const t = cleanText(node.textContent);
                const href = shortHref(node.getAttribute('href'), t);
                if (t && href) {
                    pushLine('[' + t + '](' + href + ')');
                    return;
                }
            }
            if (tag === 'P' || tag === 'DIV' || tag === 'SECTION' || tag === 'BLOCKQUOTE') {
                const before = lines.length;
                for (let child = node.firstChild; child; child = child.nextSibling) walk(child);
                if (lines.length > before) pushLine('');
                return;
            }
            for (let child = node.firstChild; child; child = child.nextSibling) walk(child);
        }

        walk(container);
        const full = lines.join('\n').replace(/\n{3,}/g, '\n\n').trim();
        const totalChars = full.length;
        const safeOffset = Math.min(offset, totalChars);
        const slice = full.slice(safeOffset, safeOffset + maxChars);
        const nextOffset = safeOffset + slice.length;
        const truncated = nextOffset < totalChars;
        const text = truncated
            ? slice + '\n...[' + safeOffset + '..' + nextOffset + '/' + totalChars + ', use --offset ' + nextOffset + ']'
            : slice;

        return {
            url: location.href,
            title: document.title || '',
            text,
            totalChars,
            offset: safeOffset,
            nextOffset,
            truncated
        };
    }

    window.__linoAgent = {
        version: 2,
        snap,
        execBatch,
        execAndSnap,
        read
    };
})();
