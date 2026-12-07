(function () {
    'use strict';
    if (window.__vellumPasskeyBridgeInstalled) {
        return;
    }
    try {
        Object.defineProperty(window, '__vellumPasskeyBridgeInstalled', {
            value: true,
            enumerable: false,
            configurable: true
        });
    } catch (_) {}

    if (typeof window.PublicKeyCredential === 'undefined' || !navigator.credentials) {
        return;
    }

    const origIsUVPAA = typeof PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable === 'function'
        ? PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable.bind(PublicKeyCredential)
        : null;
    const origCreate = typeof navigator.credentials.create === 'function'
        ? navigator.credentials.create.bind(navigator.credentials)
        : null;
    const origGet = typeof navigator.credentials.get === 'function'
        ? navigator.credentials.get.bind(navigator.credentials)
        : null;

    if (!origCreate || !origGet) {
        return;
    }

    const pending = new Map();
    let seq = 0;

    try {
        Object.defineProperty(window, '__vellumPasskeyResolve', {
            enumerable: false,
            configurable: true,
            value: function (requestId, payload) {
                const entry = pending.get(requestId);
                if (!entry) return;
                pending.delete(requestId);
                entry.resolve(payload);
            }
        });
    } catch (_) {}

    function postBridge(name, body) {
        try {
            if (window.__vellumBridge && typeof window.__vellumBridge.postMessage === 'function') {
                return Boolean(window.__vellumBridge.postMessage(name, body));
            }
            if (typeof window.__vellumNativePost === 'function') {
                window.__vellumNativePost(JSON.stringify({ name: name, body: body }));
                return true;
            }
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[name]) {
                window.webkit.messageHandlers[name].postMessage(body);
                return true;
            }
        } catch (_) {}
        return false;
    }

    function callNative(payload) {
        return new Promise((resolve) => {
            const requestId = 'pk_' + (++seq) + '_' + Date.now();
            pending.set(requestId, { resolve });
            const sent = postBridge('passkey', Object.assign({ requestId }, payload));
            if (!sent) {
                pending.delete(requestId);
                resolve({ fallback: true });
            }
        });
    }

    function bufferToBase64URL(buf) {
        if (!buf) return '';
        const bytes = buf instanceof Uint8Array
            ? buf
            : (ArrayBuffer.isView(buf) ? new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength) : new Uint8Array(buf));
        let binary = '';
        for (let i = 0; i < bytes.length; i++) {
            binary += String.fromCharCode(bytes[i]);
        }
        return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
    }

    function base64URLToArrayBuffer(b64url) {
        if (!b64url) return new ArrayBuffer(0);
        let b64 = b64url.replace(/-/g, '+').replace(/_/g, '/');
        while (b64.length % 4) b64 += '=';
        const bin = atob(b64);
        const bytes = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) {
            bytes[i] = bin.charCodeAt(i);
        }
        return bytes.buffer;
    }

    let nativePlatformAvailablePromise = null;

    function getNativePlatformAvailable() {
        if (!nativePlatformAvailablePromise) {
            nativePlatformAvailablePromise = origIsUVPAA
                ? origIsUVPAA().catch(() => false)
                : Promise.resolve(false);
        }
        return nativePlatformAvailablePromise;
    }

    async function shouldUseVellumBridge() {
        const chromiumHasTouchID = await getNativePlatformAvailable();
        if (chromiumHasTouchID) {
            return false;
        }
        const res = await callNative({ action: 'isAvailable' });
        return !!(res && res.ok && res.available);
    }

    if (origIsUVPAA) {
        try {
            Object.defineProperty(PublicKeyCredential, 'isUserVerifyingPlatformAuthenticatorAvailable', {
                configurable: true,
                value: async function () {
                    const chromiumHas = await getNativePlatformAvailable();
                    if (chromiumHas) return true;
                    const res = await callNative({ action: 'isAvailable' });
                    return !!(res && res.ok && res.available);
                }
            });
        } catch (_) {}
    }

    function buildAttestationCredential(res) {
        const rawId = base64URLToArrayBuffer(res.rawId);
        const clientDataJSON = base64URLToArrayBuffer(res.clientDataJSON);
        const attestationObject = base64URLToArrayBuffer(res.attestationObject);
        const authData = base64URLToArrayBuffer(res.authenticatorData);
        const publicKey = base64URLToArrayBuffer(res.publicKey);
        const transports = Array.isArray(res.transports) ? res.transports : ['internal'];
        const alg = typeof res.publicKeyAlgorithm === 'number' ? res.publicKeyAlgorithm : -7;

        const response = Object.create(
            typeof AuthenticatorAttestationResponse !== 'undefined'
                ? AuthenticatorAttestationResponse.prototype
                : Object.prototype
        );
        Object.defineProperties(response, {
            clientDataJSON: { value: clientDataJSON, enumerable: true },
            attestationObject: { value: attestationObject, enumerable: true },
            getTransports: { value: () => transports.slice() },
            getAuthenticatorData: { value: () => authData },
            getPublicKey: { value: () => publicKey },
            getPublicKeyAlgorithm: { value: () => alg }
        });

        const cred = Object.create(PublicKeyCredential.prototype);
        Object.defineProperties(cred, {
            id: { value: res.id, enumerable: true },
            rawId: { value: rawId, enumerable: true },
            type: { value: 'public-key', enumerable: true },
            authenticatorAttachment: { value: 'platform', enumerable: true },
            response: { value: response, enumerable: true },
            getClientExtensionResults: { value: () => ({}) },
            toJSON: {
                value: () => ({
                    id: res.id,
                    rawId: res.rawId,
                    type: 'public-key',
                    authenticatorAttachment: 'platform',
                    response: {
                        clientDataJSON: res.clientDataJSON,
                        attestationObject: res.attestationObject,
                        transports: transports
                    },
                    clientExtensionResults: {}
                })
            }
        });
        return cred;
    }

    function buildAssertionCredential(res) {
        const rawId = base64URLToArrayBuffer(res.rawId);
        const clientDataJSON = base64URLToArrayBuffer(res.clientDataJSON);
        const authenticatorData = base64URLToArrayBuffer(res.authenticatorData);
        const signature = base64URLToArrayBuffer(res.signature);
        const userHandle = res.userHandle ? base64URLToArrayBuffer(res.userHandle) : null;

        const response = Object.create(
            typeof AuthenticatorAssertionResponse !== 'undefined'
                ? AuthenticatorAssertionResponse.prototype
                : Object.prototype
        );
        Object.defineProperties(response, {
            clientDataJSON: { value: clientDataJSON, enumerable: true },
            authenticatorData: { value: authenticatorData, enumerable: true },
            signature: { value: signature, enumerable: true },
            userHandle: { value: userHandle, enumerable: true }
        });

        const cred = Object.create(PublicKeyCredential.prototype);
        Object.defineProperties(cred, {
            id: { value: res.id, enumerable: true },
            rawId: { value: rawId, enumerable: true },
            type: { value: 'public-key', enumerable: true },
            authenticatorAttachment: { value: 'platform', enumerable: true },
            response: { value: response, enumerable: true },
            getClientExtensionResults: { value: () => ({}) },
            toJSON: {
                value: () => ({
                    id: res.id,
                    rawId: res.rawId,
                    type: 'public-key',
                    authenticatorAttachment: 'platform',
                    response: {
                        clientDataJSON: res.clientDataJSON,
                        authenticatorData: res.authenticatorData,
                        signature: res.signature,
                        userHandle: res.userHandle || null
                    },
                    clientExtensionResults: {}
                })
            }
        });
        return cred;
    }

    const credTarget = (typeof CredentialsContainer !== 'undefined' && CredentialsContainer.prototype)
        ? CredentialsContainer.prototype
        : navigator.credentials;

    try {
        Object.defineProperty(credTarget, 'create', {
            configurable: true,
            enumerable: true,
            writable: true,
            value: async function (options) {
                if (!options || !options.publicKey) {
                    return origCreate(options);
                }
                const pk = options.publicKey;
                if (pk.authenticatorSelection && pk.authenticatorSelection.authenticatorAttachment === 'cross-platform') {
                    return origCreate(options);
                }
                if (!(await shouldUseVellumBridge())) {
                    return origCreate(options);
                }

                const excludeIds = Array.isArray(pk.excludeCredentials)
                    ? pk.excludeCredentials.map((c) => bufferToBase64URL(c && c.id)).filter(Boolean)
                    : [];

                const res = await callNative({
                    action: 'create',
                    origin: window.location.origin,
                    rpId: (pk.rp && pk.rp.id) || window.location.hostname,
                    rpName: (pk.rp && pk.rp.name) || '',
                    challenge: bufferToBase64URL(pk.challenge),
                    userId: pk.user && pk.user.id ? bufferToBase64URL(pk.user.id) : '',
                    userName: (pk.user && pk.user.name) || '',
                    userDisplayName: (pk.user && pk.user.displayName) || '',
                    excludeCredentialIds: excludeIds
                });

                if (!res || res.fallback) {
                    return origCreate(options);
                }
                if (res.error) {
                    throw new DOMException(res.message || 'Passkey creation failed', res.error);
                }
                return buildAttestationCredential(res);
            }
        });

        Object.defineProperty(credTarget, 'get', {
            configurable: true,
            enumerable: true,
            writable: true,
            value: async function (options) {
                // CEF Alloy style has no native Chrome FedCM account chooser; reject FedCM promptly
                // so OAuth SDKs (e.g. Google Identity Services) immediately fall back to popup OAuth.
                if (options && options.identity && !options.publicKey) {
                    throw new DOMException('FedCM is unavailable in embedded Chromium.', 'NotAllowedError');
                }
                if (!options || !options.publicKey || options.mediation === 'conditional') {
                    return origGet.call(navigator.credentials, options);
                }
                const pk = options.publicKey;
                if (!(await shouldUseVellumBridge())) {
                    return origGet(options);
                }

                const allowIds = Array.isArray(pk.allowCredentials)
                    ? pk.allowCredentials.map((c) => bufferToBase64URL(c && c.id)).filter(Boolean)
                    : [];

                const res = await callNative({
                    action: 'get',
                    origin: window.location.origin,
                    rpId: pk.rpId || window.location.hostname,
                    challenge: bufferToBase64URL(pk.challenge),
                    allowCredentialIds: allowIds
                });

                if (!res || res.fallback) {
                    return origGet(options);
                }
                if (res.error) {
                    throw new DOMException(res.message || 'Passkey authentication failed', res.error);
                }
                return buildAssertionCredential(res);
            }
        });
    } catch (_) {}
})();
