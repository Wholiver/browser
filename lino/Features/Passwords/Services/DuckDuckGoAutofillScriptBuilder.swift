import Foundation

enum DuckDuckGoAutofillScriptBuilder {
    static let bundleResourceName = "duckduckgo-autofill"
    static let runtimeRequestMessageName = "linoRequestAutofillRuntime"

    static let messageHandlerNames: [String] = [
        runtimeRequestMessageName,
        "getRuntimeConfiguration",
        "getAvailableInputTypes",
        "showAutofillParent",
        "closeAutofillParent",
        "getSelectedCredentials",
        "storeFormData",
        "pmHandlerOpenManagePasswords",
        "emailHandlerCheckAppSignedInStatus",
        "getIncontextSignupDismissedAt",
        "setIncontextSignupPermanentlyDismissedAt",
        "checkCredentialsProviderStatus",
        "credentialsImportFlowPermanentlyDismissed",
        "sendJSPixel"
    ]

    private struct SplitTemplateKey: Hashable {
        let languageCode: String
        let isEnabled: Bool
        let isAutofillEnabled: Bool
        let isSaveEnabled: Bool
    }

    private struct SplitTemplate {
        let segments: [String]
    }

    private static let lock = NSLock()
    private static var cachedTemplate: String?
    private static var splitTemplateCache: [SplitTemplateKey: SplitTemplate] = [:]

    static func loadTemplate() -> String? {
        lock.lock()
        if let cachedTemplate {
            lock.unlock()
            return cachedTemplate
        }
        lock.unlock()

        let url = Bundle.main.url(forResource: bundleResourceName, withExtension: "js")
            ?? Bundle(for: PasswordManagerService.self).url(forResource: bundleResourceName, withExtension: "js")
        guard let url,
              let rawTemplate = try? String(contentsOf: url, encoding: .utf8)
        else {
            return nil
        }
        let template = applyPerformancePatches(to: rawTemplate)

        lock.lock()
        cachedTemplate = template
        lock.unlock()
        return template
    }

    /// Applies lightweight runtime patches to the vendored DuckDuckGo autofill script once at load time:
    /// 1. Suppresses unconditional `closeAutofillParent` XPC messages on every webpage click when no overlay is open.
    /// 2. Fast-filters `MutationObserver` DOM additions that contain no `<input>` or shadow root so infinite-scroll
    ///    pages never trigger full-document `querySelectorAll` rescans.
    /// 3. Gives the `requestIdleCallback` fallback a 120ms breathing window so initial scanning never stalls first paint.
    static func applyPerformancePatches(to rawTemplate: String) -> String {
        var patched = rawTemplate

        // 1. Avoid sending `closeAutofillParent` IPC on every click when no autofill popup is shown.
        let clickTarget = """
              if (trigger !== "pointerdown") {
                if (__privateGet(this, _state) !== "parentShown") {
                  return;
                }
              }
        """
        let clickReplacement = """
              if (__privateGet(this, _state) !== "parentShown") {
                return;
              }
        """
        patched = patched.replacingOccurrences(of: clickTarget, with: clickReplacement)

        // 2. Skip non-text-input DOM subtrees in MutationObserver so scrolling feeds and checkbox-heavy apps never rescan.
        let mutObsTarget = """
                    for (const addedNode of mutationRecord.addedNodes) {
                      if (!(addedNode instanceof HTMLElement)) continue;
                      if (addedNode.nodeName === "DDG-AUTOFILL") continue;
                      outgoing.push(addedNode);
                    }
                  }
                }
                this.enqueue(outgoing);
        """
        let mutObsReplacement = """
                    for (const addedNode of mutationRecord.addedNodes) {
                      if (!(addedNode instanceof HTMLElement)) continue;
                      if (addedNode.nodeName === "DDG-AUTOFILL") continue;
                      if (addedNode.tagName === "INPUT") {
                        const tp = (addedNode.type || "text").toLowerCase();
                        if (tp === "checkbox" || tp === "radio" || tp === "hidden" || tp === "button" || tp === "submit" || tp === "range") continue;
                      } else if (!addedNode.shadowRoot) {
                        const ins = addedNode.getElementsByTagName("input");
                        if (ins.length === 0) continue;
                        let hasEligible = false;
                        for (let i = 0; i < ins.length; i++) {
                          const tp = (ins[i].type || "text").toLowerCase();
                          if (tp !== "checkbox" && tp !== "radio" && tp !== "hidden" && tp !== "button" && tp !== "submit" && tp !== "range") {
                            hasEligible = true;
                            break;
                          }
                        }
                        if (!hasEligible) continue;
                      }
                      outgoing.push(addedNode);
                    }
                  }
                }
                if (outgoing.length > 0) this.enqueue(outgoing);
        """
        patched = patched.replacingOccurrences(of: mutObsTarget, with: mutObsReplacement)

        // 3. Yield initial scan slightly past first paint / hydration instead of 1ms timeout.
        let idleTarget = """
                timeRemaining: function() {
                  return Math.max(0, 50 - (Date.now() - start));
                }
              });
            }, 1);
        """
        let idleReplacement = """
                timeRemaining: function() {
                  return Math.max(0, 50 - (Date.now() - start));
                }
              });
            }, 120);
        """
        patched = patched.replacingOccurrences(of: idleTarget, with: idleReplacement)

        // 4. Short-circuit global pointerdown submit-button matcher when no password/login forms exist on the page.
        let globalPointerTarget = """
            window.addEventListener(
              "pointerdown",
              (event) => {
                const realTarget = pierceShadowTree(event);
        """
        let globalPointerReplacement = """
            window.addEventListener(
              "pointerdown",
              (event) => {
                if (forms.size === 0) return;
                const realTarget = pierceShadowTree(event);
        """
        patched = patched.replacingOccurrences(of: globalPointerTarget, with: globalPointerReplacement)

        // 5. Short-circuit resource PerformanceObserver when no forms exist on the page.
        let perfObsTarget = """
            const observer = new PerformanceObserver((list) => {
              const formsArray = [...forms.values()];
        """
        let perfObsReplacement = """
            const observer = new PerformanceObserver((list) => {
              if (forms.size === 0) return;
              const formsArray = [...forms.values()];
        """
        patched = patched.replacingOccurrences(of: perfObsTarget, with: perfObsReplacement)

        // 6. Fast-path scanOnClick when clicked/focused element is neither an <input> nor a shadow host.
        let scanOnClickTarget = """
            scanOnClick(event) {
              if (this.isStopped || !(event.target instanceof Element)) return;
              window.performance?.mark?.("scan_shadow:init:start");
        """
        let scanOnClickReplacement = """
            scanOnClick(event) {
              if (this.isStopped || !(event.target instanceof Element)) return;
              if (!(event.target instanceof HTMLInputElement) && !event.target.shadowRoot) return;
              window.performance?.mark?.("scan_shadow:init:start");
        """
        patched = patched.replacingOccurrences(of: scanOnClickTarget, with: scanOnClickReplacement)

        // 7. Lazy-boot gate: avoid executing 804 KB of autofill initialization, DOM observers, and XPC IPC
        // on pages and iframes with no password/email/login inputs until a real user focuses an eligible input.
        return """
        (function() {
          if (window.__linoAutofillRuntimeLoaded) return;
          window.__linoAutofillRuntimeLoaded = true;
          var __linoAutofillBooted = false;
          function __linoBootAutofill() {
            if (__linoAutofillBooted) return;
            __linoAutofillBooted = true;
        \(patched)
          }
          function __linoIsLoginishInput(el) {
            if (!el || el.tagName !== 'INPUT') return false;
            var tp = (el.type || 'text').toLowerCase();
            if (tp === 'password' || tp === 'email') return true;
            if (tp !== 'text' && tp !== 'tel' && tp !== 'url' && tp !== 'search' && tp !== '') return false;
            var auto = (el.getAttribute('autocomplete') || '').toLowerCase();
            if (auto.indexOf('username') !== -1 || auto.indexOf('password') !== -1 || auto.indexOf('email') !== -1 || auto.indexOf('current-password') !== -1 || auto.indexOf('new-password') !== -1) return true;
            var name = ((el.getAttribute('name') || '') + ' ' + (el.id || '')).toLowerCase();
            return name.indexOf('pass') !== -1 || name.indexOf('user') !== -1 || name.indexOf('login') !== -1 || name.indexOf('email') !== -1 || name.indexOf('account') !== -1;
          }
          if (window.__linoForceBootAutofill || document.querySelector('input[type="password"]')) {
            __linoBootAutofill();
          } else {
            var __linoOnFocusIn = function(e) {
              if (!e || !e.isTrusted) return;
              if (!__linoIsLoginishInput(e.target)) return;
              document.removeEventListener('focusin', __linoOnFocusIn, true);
              __linoBootAutofill();
            };
            document.addEventListener('focusin', __linoOnFocusIn, { capture: true, passive: true });
          }
        })();
        """
    }

    /// Tiny (~1 KB) sentinel script injected into pages and iframes at document end.
    /// Avoids transferring and parsing the 804 KB DuckDuckGo autofill bundle in JavaScriptCore on
    /// non-login pages and iframes; requests on-demand runtime injection only when a login input
    /// exists or the user focuses an eligible text/email/password input.
    static func buildLoaderScript(secret: String) -> String {
        let payloadJSON = encodeJSONString(["messageHandling": ["secret": secret]]) ?? "{}"
        return """
        (function() {
          if (window.__linoAutofillLoaderInstalled || window.__linoAutofillRuntimeLoaded) return;
          var protocol = location.protocol;
          if (protocol !== 'http:' && protocol !== 'https:') return;
          window.__linoAutofillLoaderInstalled = true;
          function requestRuntime() {
            if (window.__linoAutofillRequested) return;
            window.__linoAutofillRequested = true;
            window.__linoForceBootAutofill = true;
            try {
              var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(runtimeRequestMessageName);
              if (handler) {
                handler.postMessage(\(payloadJSON));
              }
            } catch (_) {}
          }
          function isLoginishInput(el) {
            if (!el || el.tagName !== 'INPUT') return false;
            var tp = (el.type || 'text').toLowerCase();
            if (tp === 'password') return true;
            if (tp === 'email') return true;
            if (tp !== 'text' && tp !== 'tel' && tp !== 'url' && tp !== '') return false;
            var auto = (el.getAttribute('autocomplete') || '').toLowerCase();
            if (auto.indexOf('username') !== -1 || auto.indexOf('password') !== -1 || auto.indexOf('email') !== -1 || auto.indexOf('current-password') !== -1 || auto.indexOf('new-password') !== -1) return true;
            var name = ((el.getAttribute('name') || '') + ' ' + (el.id || '')).toLowerCase();
            return name.indexOf('pass') !== -1 || name.indexOf('user') !== -1 || name.indexOf('login') !== -1 || name.indexOf('email') !== -1 || name.indexOf('account') !== -1;
          }
          // Eager-boot ONLY when a real password field exists. Newsletter/email widgets
          // (NewsSite benchmarks, footers) must not pull the 804 KB runtime into every iframe.
          if (document.querySelector('input[type="password"]')) {
            requestRuntime();
          } else {
            var onFocusIn = function(e) {
              if (!e || !e.isTrusted) return;
              if (!isLoginishInput(e.target)) return;
              document.removeEventListener('focusin', onFocusIn, true);
              requestRuntime();
            };
            document.addEventListener('focusin', onFocusIn, { capture: true, passive: true });
          }
        })();
        """
    }

    static func buildScript(
        secret: String,
        languageCode: String = currentTwoLetterLanguageCode(),
        isEnabled: Bool = true,
        isAutofillEnabled: Bool = true,
        isSaveEnabled: Bool = true
    ) -> String? {
        let key = SplitTemplateKey(
            languageCode: languageCode,
            isEnabled: isEnabled,
            isAutofillEnabled: isAutofillEnabled,
            isSaveEnabled: isSaveEnabled
        )
        lock.lock()
        let cachedSplit = splitTemplateCache[key]
        lock.unlock()

        if let cachedSplit {
            return cachedSplit.segments.joined(separator: secret)
        }

        guard let template = loadTemplate() else {
            return nil
        }
        let configuredWithPlaceholder = injectConfiguration(
            into: template,
            secret: "PLACEHOLDER_SECRET",
            languageCode: languageCode,
            isEnabled: isEnabled,
            isAutofillEnabled: isAutofillEnabled,
            isSaveEnabled: isSaveEnabled
        )
        let segments = configuredWithPlaceholder.components(separatedBy: "PLACEHOLDER_SECRET")
        lock.lock()
        if splitTemplateCache.count >= 8 {
            splitTemplateCache.removeAll()
        }
        splitTemplateCache[key] = SplitTemplate(segments: segments)
        lock.unlock()
        return segments.joined(separator: secret)
    }

    static func injectConfiguration(
        into template: String,
        secret: String,
        languageCode: String = "en",
        isEnabled: Bool = true,
        isAutofillEnabled: Bool = true,
        isSaveEnabled: Bool = true
    ) -> String {
        let handlerNamesJSON = encodeJSONString(messageHandlerNames) ?? "[]"
        let contentScopeJSON = encodeJSONString(makeContentScopeObject(isEnabled: isEnabled)) ?? "{}"
        let userPreferencesJSON = encodeJSONString(
            makeUserPreferencesObject(
                languageCode: languageCode,
                isAutofillEnabled: isEnabled && isAutofillEnabled,
                isSaveEnabled: isEnabled && isSaveEnabled
            )
        ) ?? "{}"
        let availableInputTypesJSON = encodeJSONString(makeAvailableInputTypesObject(hasCredentials: false)) ?? "{}"

        var output = template
        let replacements: [(String, String)] = [
            ("// INJECT isApp HERE", "isApp = true;"),
            ("// INJECT isTopFrame HERE", "isTopFrame = false;"),
            ("// INJECT supportsTopFrame HERE", "supportsTopFrame = true;"),
            ("// INJECT hasModernWebkitAPI HERE", "hasModernWebkitAPI = true;"),
            ("// INJECT isWindows HERE", "isWindows = false;"),
            ("// INJECT webkitMessageHandlerNames HERE", "webkitMessageHandlerNames = \(handlerNamesJSON);"),
            ("// INJECT isDDGTestMode HERE", "isDDGTestMode = false;"),
            ("// INJECT contentScope HERE", "contentScope = \(contentScopeJSON);"),
            ("// INJECT userUnprotectedDomains HERE", "userUnprotectedDomains = [];"),
            ("// INJECT userPreferences HERE", "userPreferences = \(userPreferencesJSON);"),
            ("// INJECT availableInputTypes HERE", "availableInputTypes = \(availableInputTypesJSON);"),
            ("PLACEHOLDER_SECRET", secret)
        ]

        for (placeholder, replacement) in replacements {
            output = output.replacingOccurrences(of: placeholder, with: replacement)
        }
        return output
    }

    static func makeRuntimeConfigurationJSON(
        isEnabled: Bool,
        isAutofillEnabled: Bool,
        isSaveEnabled: Bool,
        languageCode: String = currentTwoLetterLanguageCode()
    ) -> String {
        let payload: [String: Any] = [
            "success": [
                "contentScope": makeContentScopeObject(isEnabled: isEnabled),
                "userPreferences": makeUserPreferencesObject(
                    languageCode: languageCode,
                    isAutofillEnabled: isEnabled && isAutofillEnabled,
                    isSaveEnabled: isEnabled && isSaveEnabled
                ),
                "userUnprotectedDomains": []
            ]
        ]
        return encodeJSONString(payload) ?? "{\"success\":{}}"
    }

    static func makeAvailableInputTypesJSON(hasCredentials: Bool) -> String {
        let payload: [String: Any] = [
            "success": makeAvailableInputTypesObject(hasCredentials: hasCredentials)
        ]
        return encodeJSONString(payload) ?? "{\"success\":{}}"
    }

    static func verifySecret(in body: Any, expectedSecret: String) -> Bool {
        guard !expectedSecret.isEmpty,
              let dict = body as? [String: Any],
              let handling = dict["messageHandling"] as? [String: Any],
              let receivedSecret = handling["secret"] as? String
        else {
            return false
        }
        return receivedSecret == expectedSecret
    }

    static func currentTwoLetterLanguageCode() -> String {
        let identifier = LocalizationManager.shared.locale.identifier
        let prefix = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)?.lowercased() ?? "en"
        return prefix.count == 2 ? prefix : "en"
    }

    private static func makeContentScopeObject(isEnabled: Bool) -> [String: Any] {
        [
            "features": [
                "autofill": [
                    "state": isEnabled ? "enabled" : "disabled",
                    "exceptions": []
                ]
            ],
            "unprotectedTemporary": []
        ]
    }

    private static func makeUserPreferencesObject(
        languageCode: String,
        isAutofillEnabled: Bool,
        isSaveEnabled: Bool
    ) -> [String: Any] {
        let lang = languageCode.count == 2 ? languageCode : "en"
        let featureToggles: [String: Any] = [
            "autocomplete_attribute_support": true,
            "credentials_saving": isSaveEnabled,
            "password_generation": isAutofillEnabled,
            "emailProtection": false,
            "emailProtection_incontext_signup": false,
            "inputType_identities": false,
            "inputType_credentials": isAutofillEnabled,
            "inputType_creditCards": false,
            "input_focus_api": false,
            "inlineIcon_credentials": isAutofillEnabled,
            "unknown_username_categorization": true,
            "password_variant_categorization": true,
            "partial_form_saves": isSaveEnabled
        ]

        return [
            "platform": [
                "name": "macos"
            ],
            "language": lang,
            "features": [
                "autofill": [
                    "settings": [
                        "featureToggles": featureToggles
                    ]
                ]
            ]
        ]
    }

    private static func makeAvailableInputTypesObject(hasCredentials: Bool) -> [String: Any] {
        [
            "credentials": [
                "username": hasCredentials,
                "password": hasCredentials
            ],
            "identities": [
                "firstName": false,
                "middleName": false,
                "lastName": false,
                "birthdayDay": false,
                "birthdayMonth": false,
                "birthdayYear": false,
                "addressStreet": false,
                "addressStreet2": false,
                "addressCity": false,
                "addressProvince": false,
                "addressPostalCode": false,
                "addressCountryCode": false,
                "phone": false,
                "emailAddress": false
            ],
            "creditCards": [
                "cardName": false,
                "cardSecurityCode": false,
                "expirationMonth": false,
                "expirationYear": false,
                "cardNumber": false
            ],
            "email": false
        ]
    }

    static func encodeJSONString(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let string = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return string
    }
}
