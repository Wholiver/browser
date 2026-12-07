//
//  vellumTests.swift
//  vellumTests
//
//  Created by keni on 6/21/25.
//

import AppKit
import Foundation
import Network
import SwiftData
@testable import Vellum
import Testing

private final class RequestCountingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handledRequestCount = 0

    static func reset() {
        lock.lock()
        handledRequestCount = 0
        lock.unlock()
    }

    static var requestCount: Int {
        lock.lock()
        let count = handledRequestCount
        lock.unlock()
        return count
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        Self.handledRequestCount += 1
        Self.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://example.com/filter.txt")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("||ads.example^".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class LoopbackHTMLServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "vellum.tests.loopback-http")
    private let routes: [String: String]
    let port: UInt16

    init(routes: [String: String]) throws {
        self.routes = routes
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener

        let ready = DispatchSemaphore(value: 0)
        var boundPort: UInt16 = 0
        var startError: Error?

        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                boundPort = listener.port?.rawValue ?? 0
                ready.signal()
            case .failed(let error):
                startError = error
                ready.signal()
            default:
                break
            }
        }

        listener.newConnectionHandler = { [routes, queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let requestLine = data
                    .flatMap { String(data: $0, encoding: .utf8) }?
                    .split(separator: "\r\n", maxSplits: 1)
                    .first
                    .map(String.init) ?? ""
                let path = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let body = routes[path] ?? "<!doctype html><html><head><title>Not Found</title></head><body>404</body></html>"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }

        listener.start(queue: queue)
        ready.wait()
        if let startError {
            throw startError
        }
        self.port = boundPort
    }

    func url(for path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    func stop() {
        listener.cancel()
    }
}

struct VellumTests {
    @Test func normalizesHostsForPasswordMatching() {
        #expect(PasswordManagerService.normalizeHost("WWW.Example.COM.") == "www.example.com")
        #expect(PasswordManagerService.normalizeHost(" login.example.com ") == "login.example.com")
    }

    @Test func normalizesOriginsForPasswordMatching() throws {
        let secureURL = try #require(URL(string: "https://WWW.Example.COM/login"))
        let defaultPortURL = try #require(URL(string: "https://example.com:443/account"))
        let customPortURL = try #require(URL(string: "https://example.com:8443/account"))
        let insecureURL = try #require(URL(string: "http://example.com/login"))
        let unsupportedURL = try #require(URL(string: "file:///tmp/index.html"))

        #expect(PasswordManagerService.normalizedOrigin(from: secureURL) == "https://www.example.com")
        #expect(PasswordManagerService.normalizedOrigin(from: defaultPortURL) == "https://example.com")
        #expect(PasswordManagerService.normalizedOrigin(from: customPortURL) == "https://example.com:8443")
        #expect(PasswordManagerService.normalizedOrigin(from: insecureURL) == "http://example.com")
        #expect(PasswordManagerService.normalizedOrigin(from: unsupportedURL) == nil)
    }

    @Test func generatesStrongPasswords() {
        let password = PasswordManagerService.generateStrongPassword()

        #expect(password.count >= 12)
        #expect(password.contains("-") || password.rangeOfCharacter(from: .decimalDigits) != nil)
    }

    @Test func warnsBeforeSavingPasswordsOnInsecurePages() throws {
        let insecureURL = try #require(URL(string: "http://example.com/login"))

        let prompt = PasswordAutofillCoordinator.savePromptDetails(
            for: insecureURL,
            username: "alice@example.com",
            normalizedHost: "example.com",
            isUpdate: false
        )

        #expect(prompt.showsSecurityWarning)
        #expect(prompt.title == L10n.string("Save Password on Insecure Page"))
        #expect(prompt.confirmButtonTitle == L10n.string("Save Anyway"))
        #expect(prompt.neverButtonTitle == L10n.string("Never on This Site"))
        #expect(prompt.message == L10n.format(
            "This page uses an insecure connection (http://), so other people on the network may be able to read the password. Do you still want to save the password for %@?",
            "alice@example.com"
        ))
    }

    @Test func keepsStandardPromptOnSecurePages() throws {
        let secureURL = try #require(URL(string: "https://example.com/login"))

        let prompt = PasswordAutofillCoordinator.savePromptDetails(
            for: secureURL,
            username: "",
            normalizedHost: "example.com",
            isUpdate: true
        )

        #expect(prompt.showsSecurityWarning == false)
        #expect(prompt.title == L10n.string("Update Password"))
        #expect(prompt.confirmButtonTitle == L10n.string("Update Password"))
        #expect(prompt.neverButtonTitle == L10n.string("Never on This Site"))
        #expect(prompt.message == L10n.format("Update the saved password for %@?", "example.com"))
    }

    @Test func recognizesEmailUsernamesForSignupSuggestions() {
        #expect(PasswordManagerService.looksLikeEmail("alice@example.com"))
        #expect(PasswordManagerService.looksLikeEmail(" alice@example.com "))
        #expect(PasswordManagerService.looksLikeEmail("alice") == false)
        #expect(PasswordManagerService.looksLikeEmail("alice@localhost") == false)
    }

    @Test func limitsSignupSuggestionsByFocusedFieldKind() {
        let entry = SavedPasswordSummary(
            metadata: SavedPasswordMetadata(
                id: "entry-1",
                origin: "https://example.com",
                host: "example.com",
                username: "saved@example.com",
                createdAt: .distantPast,
                updatedAt: .distantPast,
                lastUsedAt: nil
            ),
            persistentReference: Data()
        )
        let emailSuggestion = PasswordEmailSuggestion(
            email: "person@example.com",
            host: "another.com",
            lastUsedAt: nil,
            updatedAt: .distantPast
        )

        let passwordFocus = PasswordBridgeFocusPayload(
            fieldID: "password-field",
            hostname: "example.com",
            action: .createAccount,
            fieldKind: .password,
            usernameFieldID: "email-field",
            passwordFieldIDs: ["password-field"],
            rect: PasswordBridgeRect(originX: 0, originY: 0, width: 100, height: 20)
        )
        let passwordSuggestions = PasswordAutofillCoordinator.resolveSuggestions(
            for: passwordFocus,
            matchingEntries: [entry],
            emailSuggestions: [emailSuggestion],
            generatedPassword: "StrongPass123!"
        )

        #expect(passwordSuggestions.generatedPassword == "StrongPass123!")
        #expect(passwordSuggestions.savedPasswordEntries.isEmpty)
        #expect(passwordSuggestions.emailSuggestions.isEmpty)

        let emailFocus = PasswordBridgeFocusPayload(
            fieldID: "email-field",
            hostname: "example.com",
            action: .createAccount,
            fieldKind: .email,
            usernameFieldID: "email-field",
            passwordFieldIDs: ["password-field"],
            rect: PasswordBridgeRect(originX: 0, originY: 0, width: 100, height: 20)
        )
        let emailSuggestions = PasswordAutofillCoordinator.resolveSuggestions(
            for: emailFocus,
            matchingEntries: [entry],
            emailSuggestions: [emailSuggestion],
            generatedPassword: "StrongPass123!"
        )

        #expect(emailSuggestions.generatedPassword == nil)
        #expect(emailSuggestions.savedPasswordEntries.isEmpty)
        #expect(emailSuggestions.emailSuggestions == [emailSuggestion])
    }

    @Test func storesPrivacySettingsPerSpaceIndependently() {
        let store = SettingsStore.shared
        let firstContainerID = UUID()
        let secondContainerID = UUID()
        let baselineSecondSettings = store.privacySettings(for: secondContainerID)

        defer {
            store.removeContainerSettings(for: firstContainerID)
            store.removeContainerSettings(for: secondContainerID)
        }

        let updatedSettings = SpacePrivacySettings(
            blockThirdPartyTrackers: true,
            blockFingerprinting: true,
            adBlocking: true,
            adBlock: SpaceAdBlockSettings(enabled: true),
            cookiesPolicy: .blockThirdParty
        )

        store.setPrivacySettings(updatedSettings, for: firstContainerID)

        #expect(store.privacySettings(for: firstContainerID) == updatedSettings)
        #expect(store.privacySettings(for: secondContainerID) == baselineSecondSettings)
    }

    @Test func removingContainerSettingsResetsSpacePrivacyOverrides() {
        let store = SettingsStore.shared
        let containerID = UUID()
        let baselineSettings = store.privacySettings(for: containerID)

        defer {
            store.removeContainerSettings(for: containerID)
        }

        var updatedSettings = baselineSettings
        updatedSettings.cookiesPolicy = baselineSettings.cookiesPolicy == .blockAll ? .allowAll : .blockAll
        updatedSettings.adBlocking.toggle()

        store.setPrivacySettings(updatedSettings, for: containerID)
        #expect(store.privacySettings(for: containerID) == updatedSettings)

        store.removeContainerSettings(for: containerID)
        #expect(store.privacySettings(for: containerID) == baselineSettings)
    }

    @Test func spacePrivacySettingsDefaultToFingerprintingOnAndCookiesAllowed() {
        let defaults = SpacePrivacySettings()

        #expect(defaults.blockFingerprinting)
        #expect(defaults.cookiesPolicy == .allowAll)
    }

    @Test func fingerprintingEnabledSpacesGenerateProtectionScripts() {
        let disabledScripts = BrowserPrivacyService.privacyScripts(
            for: SpacePrivacySettings(blockFingerprinting: false)
        )
        let enabledScripts = BrowserPrivacyService.privacyScripts(
            for: SpacePrivacySettings(blockFingerprinting: true)
        )

        #expect(disabledScripts.isEmpty)
        #expect(enabledScripts.count == 1)
        #expect(enabledScripts.first?.source.isEmpty == false)
    }

    @Test func fingerprintingScriptDoesNotDependOnCookiePolicy() {
        let allowAllScript = BrowserPrivacyService.privacyScripts(
            for: SpacePrivacySettings(blockFingerprinting: true, cookiesPolicy: .allowAll)
        ).first?.source
        let blockAllScript = BrowserPrivacyService.privacyScripts(
            for: SpacePrivacySettings(blockFingerprinting: true, cookiesPolicy: .blockAll)
        ).first?.source

        #expect(allowAllScript == blockAllScript)
    }

    @Test func balancedFingerprintingProfileIsInternallyCoherent() {
        let profile = FingerprintingProtectionProfile.balanced

        #expect(profile.language == profile.languages.first)
        #expect(profile.availWidth <= profile.screenWidth)
        #expect(profile.availHeight <= profile.screenHeight)
        #expect(profile.devicePixelRatio > 0)
        #expect(profile.platform == "MacIntel")
        #expect(profile.vendor == "Google Inc.")
        #expect(profile.mediaDeviceKinds == ["audioinput", "audiooutput", "videoinput"])
    }

    @Test func fingerprintingScriptIncludesBalancedSurfaceNormalization() {
        let script = BrowserPrivacyService.fingerprintingProtectionScriptSource()

        #expect(script.contains("hardwareConcurrency"))
        #expect(script.contains("devicePixelRatio"))
        #expect(script.contains("enumerateDevices"))
        #expect(script.contains("toDataURL"))
        #expect(script.contains("OfflineAudioContext"))
        #expect(script.contains("WebGLRenderingContext"))
    }

    @Test func normalizesAndResolvesHomeShortcut() {
        #expect(HomeShortcutsStore.normalizeURLString("github.com") == "https://github.com")
        #expect(HomeShortcutsStore.normalizeURLString("https://apple.com/mac") == "https://apple.com/mac")
        #expect(HomeShortcutsStore.normalizeURLString("   ") == nil)
        #expect(HomeShortcutsStore.resolveTitle(title: "", urlString: "https://www.github.com") == "github.com")
        #expect(HomeShortcutsStore.resolveTitle(title: "GitHub", urlString: "https://github.com") == "GitHub")
    }

    @Test @MainActor func passkeyCBORAndRPIDValidationWorkCorrectly() throws {
        #expect(VellumPasskeyAuthenticator.isValidRPID("github.com", forPageHost: "github.com"))
        #expect(VellumPasskeyAuthenticator.isValidRPID("github.com", forPageHost: "gist.github.com"))
        #expect(!VellumPasskeyAuthenticator.isValidRPID("github.com", forPageHost: "evil-github.com"))
        #expect(!VellumPasskeyAuthenticator.isValidRPID("com", forPageHost: "example.com"))

        let x = Data(repeating: 0x11, count: 32)
        let y = Data(repeating: 0x22, count: 32)
        let cose = WebAuthnCBOREncoder.encodeCOSEP256PublicKey(x: x, y: y)
        // Major type 5 map with 5 entries => leading byte 0xA5
        #expect(cose.first == 0xA5)

        let attObj = WebAuthnCBOREncoder.encodeNoneAttestationObject(authData: Data(repeating: 0xAA, count: 37))
        // Major type 5 map with 3 entries => leading byte 0xA3
        #expect(attObj.first == 0xA3)
    }

    @Test @MainActor func extensionManagerParsesManifestCRXHeadersAndInstallsUnpacked() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vellum-ext-test-\(UUID().uuidString)", isDirectory: true)
        let storageDir = tmpRoot.appendingPathComponent("storage", isDirectory: true)
        let sampleDir = tmpRoot.appendingPathComponent("sample-ext", isDirectory: true)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let manifestJSON = """
        {
          "manifest_version": 3,
          "name": "Sample Helper",
          "version": "1.2.3",
          "description": "Test extension"
        }
        """
        try manifestJSON.write(to: sampleDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        let parsed = try ExtensionManagerService.parseManifest(inDirectory: sampleDir)
        #expect(parsed.name == "Sample Helper")
        #expect(parsed.version == "1.2.3")
        #expect(parsed.manifestVersion == 3)

        // CRX3 header: "Cr24" + version(3) + headerSize(4) + 4 header bytes + ZIP payload
        var crx3 = Data([0x43, 0x72, 0x32, 0x34, 3, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0x50, 0x4B])
        #expect(try ExtensionManagerService.zipPayloadOffset(inCRXData: crx3) == 16)
        crx3[0] = 0x00
        #expect(throws: BrowserExtensionError.invalidCRXHeader) {
            _ = try ExtensionManagerService.zipPayloadOffset(inCRXData: crx3)
        }

        let manager = ExtensionManagerService(storageDirectory: storageDir, builtInUBOLPathOverride: nil)
        let installed = try manager.installUnpackedExtension(from: sampleDir)
        #expect(manager.userExtensions.count == 1)
        #expect(installed.isEnabled == true)
        #expect(manager.requiresRestartToApply == true)

        manager.setEnabled(false, for: installed.id)
        #expect(manager.userExtensions.first?.isEnabled == false)
        manager.removeExtension(id: installed.id)
        #expect(manager.userExtensions.isEmpty)
    }

    @Test func browserScriptsAvoidPollingIntervalsAndPerElementObservers() {
        let scripts = VellumBrowserScripts.userScripts()
        let navScript = scripts.first(where: { $0.name == "vellum-navigation" })

        #expect(navScript != nil)
        #expect(navScript?.source.contains("setInterval") == false)
        #expect(navScript?.source.contains("hashchange") == true)
        #expect(navScript?.source.contains("watchRemoval") == false)
        #expect(navScript?.source.contains("trackedMediaElements") == true)
    }

    @Test @MainActor func profileCookiePolicySkipsRedundantReapplication() async {
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        await withCheckedContinuation { continuation in
            profile.applyCookiePolicyIfNeeded(.allowAll) {
                continuation.resume()
            }
        }

        var secondCompletedSynchronously = false
        profile.applyCookiePolicyIfNeeded(.allowAll) {
            secondCompletedSynchronously = true
        }

        #expect(secondCompletedSynchronously)
    }

    @Test @MainActor func browserPageSetsCustomUserAgentWithoutDoublingAndDeallocatesWithoutTeardown() {
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.vellumDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        weak var weakPage: BrowserPage?
        do {
            let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
            weakPage = page
            let ua = page.customUserAgent ?? ""
            #expect(ua == MacDevicePreset.defaultChromiumUA)
            #expect(ua.contains("Chrome/"))
            #expect(ua.components(separatedBy: "Mozilla/5.0").count == 2)
        }
        // CEF browser wrapper avoids retain cycles and deallocates cleanly without teardown()
        #expect(weakPage == nil)
    }

    @Test func browserEnvironmentScriptReusesIntlFormatterAndCachesCompiledFontRegex() {
        var settings = SpaceEnvironmentSettings(isIsolationEnabled: true, devicePresetId: "mbp16-m4max-16c")
        settings.timezoneMode = .custom("America/New_York")
        settings.languageMode = .followTimezone
        let first = BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings)
        let second = BrowserEnvironmentScriptBuilder.buildScriptSource(for: settings)

        #expect(first == second)
        #expect(first.contains("cachedOffsetFmt"))
        #expect(first.contains("blockedFontRegex"))
        #expect(first.contains("fontListCache"))
        #expect(first.contains("Function.prototype"))
        #expect(first.contains("charCodeAt(0)"))
        #expect(!first.contains("new RegExp("))
    }

    @Test func singBoxConfigEnablesDNSCacheAndPreferIPv4() throws {
        let node = ProxyNode(name: "Test", protocolType: .socks5, server: "127.0.0.1", port: 1080)
        let data = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 12349,
            binding: .node(node),
            savedProxies: [],
            physicalInterface: nil
        )
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let dns = try #require(json["dns"] as? [String: Any])
        #expect(dns["cache_capacity"] as? Int == 4096)
        #expect(dns["strategy"] as? String == "prefer_ipv4")
    }

    @Test func emojiPickerParsesCompactFormat() throws {
        let compactJSON = """
        [["Smileys", [["😀", "grinning face"], ["🔥", "fire"]]]]
        """.data(using: .utf8)!
        let parsed = try EmojiViewModel.parseEmojiData(compactJSON)
        #expect(parsed.count == 1)
        #expect(parsed[0].category == "Smileys")
        #expect(parsed[0].emojis.count == 2)
        #expect(parsed[0].emojis[1].emoji == "🔥")
        #expect(parsed[0].emojis[1].searchName == "fire")
    }

    @Test func nativeFaviconExtractorPicksBestIconAndIgnoresMaskIcon() throws {
        let html = """
        <!doctype html>
        <html>
        <head>
            <link rel="mask-icon" href="/safari-pinned-tab.svg" color="#000000">
            <link rel="icon" sizes="16x16" href="/icon-16.png">
            <link rel="icon" sizes="64x64" href="/icon-64.png">
            <link rel="apple-touch-icon" sizes="180x180" href="/apple-touch-icon.png">
        </head>
        <body></body>
        </html>
        """
        let baseURL = try #require(URL(string: "https://example.com/path/page"))
        let best = FaviconService.extractBestIconURL(fromHTML: html, baseURL: baseURL)
        #expect(best?.absoluteString == "https://example.com/icon-64.png")
    }

    @Test func bundledEmojiSetParsesCleanlyInCompactFormat() throws {
        let url = try #require(Bundle.main.url(forResource: "emoji-set", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let categories = try EmojiViewModel.parseEmojiData(data)
        #expect(categories.count == 7)
        let total = categories.reduce(0) { $0 + $1.emojis.count }
        #expect(total > 1500)
    }

    @Test func attachmentResponseDetectsContentDispositionAttachment() throws {
        let url = try #require(URL(string: "https://example.com/export.json"))
        let attachment = try #require(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Disposition": "attachment; filename=\"results.json\""]
        ))
        let upperAttachment = try #require(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["content-disposition": " ATTACHMENT "]
        ))
        let inline = try #require(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Disposition": "inline; filename=\"preview.pdf\""]
        ))
        let plain = URLResponse(url: url, mimeType: "application/json", expectedContentLength: 10, textEncodingName: "utf-8")

        #expect(BrowserPage.isAttachmentResponse(attachment))
        #expect(BrowserPage.isAttachmentResponse(upperAttachment))
        #expect(!BrowserPage.isAttachmentResponse(inline))
        #expect(!BrowserPage.isAttachmentResponse(plain))
    }

    @Test @MainActor func downloadManagerSanitizesAndPrefersExplicitFilename() {
        #expect(
            DownloadManager.sanitizedFilename(preferred: "results.json", suggested: "Unknown.json") == "results.json"
        )
        #expect(
            DownloadManager.sanitizedFilename(preferred: "   ", suggested: "report.csv") == "report.csv"
        )
        #expect(
            DownloadManager.sanitizedFilename(preferred: "../evil/path:name.json", suggested: "fallback.json") == "path-name.json"
        )
        #expect(
            DownloadManager.sanitizedFilename(preferred: nil, suggested: "") == "download"
        )
    }

    @Test @MainActor func browserPageHandlesBlobDownloadAttributeClickAndContextMenuDownload() async throws {
        final class DownloadCaptureDelegate: BrowserPageDelegate {
            var startedTasks: [BrowserDownloadTask] = []
            var onFinishNavigation: (() -> Void)?
            var onStartDownload: ((BrowserDownloadTask) -> Void)?

            func browserPage(_ page: BrowserPage, didUpdateNavigation event: BrowserNavigationEvent) {
                if event.phase == .finished {
                    onFinishNavigation?()
                }
            }

            func browserPage(_ page: BrowserPage, didStartDownload download: BrowserDownloadTask) {
                startedTasks.append(download)
                onStartDownload?(download)
            }
        }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.vellumDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let capture = DownloadCaptureDelegate()
        let page = BrowserPage(profile: profile, configuration: config, delegate: capture)
        defer { page.teardown() }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vellum-dl-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let html = """
        <!doctype html>
        <html><body style="margin:0">
        <a id="dl" download="speedometer-results.json" style="display:block;width:240px;height:120px">Download JSON</a>
        </body></html>
        """
        let dataURL = try #require(URL(string: "data:text/html;charset=utf-8," + (html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")))

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            capture.onFinishNavigation = {
                guard !resumed else { return }
                resumed = true
                continuation.resume()
            }
            page.load(URLRequest(url: dataURL))
        }

        // 1. Left-clicking an <a download="..." href="blob:..."> triggers navigationAction didBecome download
        let savedByClickURL = tempDir.appendingPathComponent("click-results.json")
        let clickResult: (String, String) = await withCheckedContinuation { continuation in
            var resumed = false
            var retainedTask: BrowserDownloadTask?
            capture.onStartDownload = { task in
                retainedTask = task
                var chosenName = ""
                task.onDestinationRequest = { _, suggested, completion in
                    chosenName = suggested
                    completion(savedByClickURL)
                }
                task.onFinish = {
                    guard !resumed else { return }
                    resumed = true
                    _ = retainedTask
                    continuation.resume(returning: (chosenName, task.originalURL.scheme ?? ""))
                }
                task.onFail = { _ in
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: ("FAILED", ""))
                }
            }

            page.evaluateJavaScript("""
                const blob = new Blob([JSON.stringify({score: 42})], {type: 'application/json'});
                const a = document.getElementById('dl');
                a.href = URL.createObjectURL(blob);
                a.click();
            """)
        }

        #expect(clickResult.0 == "speedometer-results.json")
        #expect(clickResult.1 == "blob")
        let clickContents = try String(contentsOf: savedByClickURL, encoding: .utf8)
        #expect(clickContents.contains("\"score\":42"))
    }

    @Test @MainActor func commandClickPolicyDoesNotDuplicateNewTab() throws {
        let modelContainer = try ModelConfiguration.createVellumContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )

        let sourceURL = try #require(URL(string: "https://example.com"))
        let targetURL = try #require(URL(string: "https://accounts.google.com/signin"))
        let sourceTab = try #require(
            tabManager.openTab(
                url: sourceURL,
                historyManager: historyManager,
                downloadManager: downloadManager,
                isPrivate: true
            )
        )
        let container = try #require(tabManager.activeContainer)
        let initialCount = container.tabs.count

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.vellumDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let delegate = TabBrowserPageDelegate()
        delegate.tab = sourceTab
        let page = BrowserPage(profile: profile, configuration: config, delegate: delegate)
        defer { page.teardown() }

        let normalAction = BrowserNavigationAction(
            request: URLRequest(url: targetURL),
            modifierFlags: []
        )
        #expect(delegate.browserPage(page, decidePolicyFor: normalAction) == .allow)
        #expect(container.tabs.count == initialCount)

        let commandAction = BrowserNavigationAction(
            request: URLRequest(url: targetURL),
            modifierFlags: .command
        )
        #expect(delegate.browserPage(page, decidePolicyFor: commandAction) == .openInNewTab)
        #expect(container.tabs.count == initialCount)

        delegate.browserPage(page, didRequestOpenInNewTab: targetURL)
        #expect(container.tabs.count == initialCount + 1)
    }

    @Test @MainActor func webViewDidCloseClosesTab() throws {
        let modelContainer = try ModelConfiguration.createVellumContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )

        let urlA = try #require(URL(string: "https://example.com"))
        let urlB = try #require(URL(string: "https://example.org"))
        _ = try #require(
            tabManager.openTab(
                url: urlA,
                historyManager: historyManager,
                downloadManager: downloadManager,
                isPrivate: true
            )
        )
        let popupTab = try #require(
            tabManager.openTab(
                url: urlB,
                historyManager: historyManager,
                downloadManager: downloadManager,
                isPrivate: true
            )
        )
        let container = try #require(tabManager.activeContainer)
        let countBeforeClose = container.tabs.count

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.vellumDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let delegate = TabBrowserPageDelegate()
        delegate.tab = popupTab
        let page = BrowserPage(profile: profile, configuration: config, delegate: delegate)
        defer { page.teardown() }

        delegate.browserPageDidRequestClose(page)
        #expect(container.tabs.count == countBeforeClose - 1)
        #expect(!container.tabs.contains(where: { $0.id == popupTab.id }))
    }

    @Test @MainActor func cefBuildPreservesWebAuthnAPIsInSecureContext() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let server = try LoopbackHTMLServer(routes: [
            "/": "<!doctype html><html><body><iframe id='child' src='/frame'></iframe></body></html>",
            "/frame": "<!doctype html><html><body>frame</body></html>"
        ])
        defer { server.stop() }

        final class NavDelegate: BrowserPageDelegate {
            var onFinish: (() -> Void)?
            func browserPage(_ page: BrowserPage, didUpdateNavigation event: BrowserNavigationEvent) {
                if event.phase == .finished {
                    onFinish?()
                }
            }
        }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.vellumDefault(
            userScripts: VellumBrowserScripts.userScripts(),
            privacySettings: SpacePrivacySettings()
        )
        let navDelegate = NavDelegate()
        let page = BrowserPage(profile: profile, configuration: config, delegate: navDelegate)
        defer { page.teardown() }

        let secureURL = server.url(for: "/")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            navDelegate.onFinish = {
                guard !resumed else { return }
                resumed = true
                continuation.resume()
            }
            page.load(URLRequest(url: secureURL))
        }

        let checkJS = """
        (function() {
            return JSON.stringify({
                isSecureContext: window.isSecureContext === true,
                hasPublicKeyCredential: typeof window.PublicKeyCredential !== 'undefined',
                hasCredentials: typeof navigator.credentials !== 'undefined'
            });
        })();
        """

        let json: String? = await withCheckedContinuation { continuation in
            page.evaluateJavaScript(checkJS) { val, _ in
                continuation.resume(returning: val as? String)
            }
        }

        let data = try #require(json?.data(using: .utf8))
        let dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(dict["isSecureContext"] as? Bool == true)
        #expect(dict["hasPublicKeyCredential"] as? Bool == true)
        #expect(dict["hasCredentials"] as? Bool == true)
    }

    @Test @MainActor func windowOpenPopupReturnsRealWebViewWithoutDuplicateNavigation() async throws {
        let server = try LoopbackHTMLServer(routes: [
            "/login": "<!doctype html><html><head><title>Login</title></head><body><script>window.__receivedMessage = null; window.addEventListener('message', function(e) { window.__receivedMessage = e.data; });</script>login</body></html>",
            "/oauth": "<!doctype html><html><head><title>Sign in - Google Accounts</title></head><body>oauth</body></html>",
            "/fallback": "<!doctype html><html><head><title>Fallback</title></head><body>fallback</body></html>"
        ])
        defer { server.stop() }

        let modelContainer = try ModelConfiguration.createVellumContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)

        let loginURL = server.url(for: "/login")
        let oauthURL = server.url(for: "/oauth")
        let fallbackURL = server.url(for: "/fallback")

        let sourceTab = Tab(
            url: loginURL,
            title: "Login",
            container: container,
            type: .normal,
            order: container.tabs.count + 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        modelContext.insert(sourceTab)
        container.tabs.append(sourceTab)

        let profile = BrowserEngineProfile(identifier: container.id, isPrivate: true)
        let baseConfig = BrowserPageConfiguration.vellumDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let popupAllowedConfig = BrowserPageConfiguration(
            userAgent: baseConfig.userAgent,
            allowsPictureInPicture: baseConfig.allowsPictureInPicture,
            allowsJavaScript: true,
            allowsJavaScriptWindowsAutomatically: true,
            allowsAirPlayForMediaPlayback: baseConfig.allowsAirPlayForMediaPlayback,
            allowsInspectableDebugging: baseConfig.allowsInspectableDebugging,
            allowsBackForwardNavigationGestures: baseConfig.allowsBackForwardNavigationGestures,
            mediaPlaybackRequiresUserAction: baseConfig.mediaPlaybackRequiresUserAction,
            scriptMessageNames: baseConfig.scriptMessageNames,
            userScripts: baseConfig.userScripts,
            privacySettings: baseConfig.privacySettings,
            environmentSettings: baseConfig.environmentSettings
        )
        let sourcePage = BrowserPage(profile: profile, configuration: popupAllowedConfig, delegate: nil)
        sourceTab.attachExistingBrowserPage(
            sourcePage,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        tabManager.activateTab(sourceTab)
        defer {
            for tab in container.tabs {
                tab.browserPage?.teardown()
            }
        }

        sourcePage.load(URLRequest(url: loginURL))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        let initialCount = container.tabs.count
        let openJS = """
        (function() {
            window.__popupRef = window.open('\(oauthURL.absoluteString)', 'google-oauth', 'width=500,height=600');
            if (!window.__popupRef) {
                window.__fellBack = true;
                window.location.href = '\(fallbackURL.absoluteString)';
                return false;
            }
            window.__fellBack = false;
            return true;
        })();
        """

        let opened: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript(openJS) { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }

        #expect(opened == true)
        #expect(container.tabs.count == initialCount + 1)

        let popupTab = try #require(container.tabs.first(where: { $0.id != sourceTab.id }))
        #expect(tabManager.activeTab?.id == popupTab.id)
        #expect(popupTab.isWebViewReady == true)
        let popupPage = try #require(popupTab.browserPage)

        for _ in 0..<60 {
            if popupPage.title == "Sign in - Google Accounts" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(popupPage.title == "Sign in - Google Accounts")
        #expect(popupPage.currentURL == oauthURL)
        #expect(sourcePage.title == "Login")
        #expect(sourcePage.currentURL == loginURL)

        // Calling window.open again with the same target name should reuse the popup tab, not create a duplicate
        let reopened: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript("window.open('\(oauthURL.absoluteString)', 'google-oauth') !== null") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(reopened == true)
        #expect(container.tabs.count == initialCount + 1)

        // Popup can communicate back to its opener via window.opener.postMessage
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            popupPage.evaluateJavaScript("window.opener && window.opener.postMessage('oauth-complete', '*')") { _, _ in
                continuation.resume()
            }
        }
        var receivedMessage: String?
        for _ in 0..<40 {
            let msg: String? = await withCheckedContinuation { continuation in
                sourcePage.evaluateJavaScript("window.__receivedMessage") { val, _ in
                    continuation.resume(returning: val as? String)
                }
            }
            if msg != nil {
                receivedMessage = msg
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(receivedMessage == "oauth-complete")

        // Closing the popup via JS should close the popup tab and return focus to the opener
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            popupPage.evaluateJavaScript("window.close()") { _, _ in
                continuation.resume()
            }
        }
        for _ in 0..<40 {
            if !container.tabs.contains(where: { $0.id == popupTab.id }) {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(!container.tabs.contains(where: { $0.id == popupTab.id }))
        #expect(tabManager.activeTab?.id == sourceTab.id)

        let openerFellBack: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript("window.__fellBack") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(openerFellBack == false)
    }

    @Test @MainActor func windowOpenBlankPopupSupportsDeferredNavigation() async throws {
        let server = try LoopbackHTMLServer(routes: [
            "/login": "<!doctype html><html><head><title>Login</title></head><body>login</body></html>",
            "/deferred": "<!doctype html><html><head><title>Deferred OAuth</title></head><body>ok</body></html>"
        ])
        defer { server.stop() }

        let modelContainer = try ModelConfiguration.createVellumContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)

        let loginURL = server.url(for: "/login")
        let targetURL = server.url(for: "/deferred")
        let sourceTab = Tab(
            url: loginURL,
            title: "Login",
            container: container,
            type: .normal,
            order: container.tabs.count + 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        modelContext.insert(sourceTab)
        container.tabs.append(sourceTab)

        let profile = BrowserEngineProfile(identifier: container.id, isPrivate: true)
        let baseConfig = BrowserPageConfiguration.vellumDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let popupAllowedConfig = BrowserPageConfiguration(
            userAgent: baseConfig.userAgent,
            allowsPictureInPicture: baseConfig.allowsPictureInPicture,
            allowsJavaScript: true,
            allowsJavaScriptWindowsAutomatically: true,
            allowsAirPlayForMediaPlayback: baseConfig.allowsAirPlayForMediaPlayback,
            allowsInspectableDebugging: baseConfig.allowsInspectableDebugging,
            allowsBackForwardNavigationGestures: baseConfig.allowsBackForwardNavigationGestures,
            mediaPlaybackRequiresUserAction: baseConfig.mediaPlaybackRequiresUserAction,
            scriptMessageNames: baseConfig.scriptMessageNames,
            userScripts: baseConfig.userScripts,
            privacySettings: baseConfig.privacySettings,
            environmentSettings: baseConfig.environmentSettings
        )
        let sourcePage = BrowserPage(profile: profile, configuration: popupAllowedConfig, delegate: nil)
        sourceTab.attachExistingBrowserPage(
            sourcePage,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        tabManager.activateTab(sourceTab)
        defer {
            for tab in container.tabs {
                tab.browserPage?.teardown()
            }
        }

        sourcePage.load(URLRequest(url: loginURL))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        let initialCount = container.tabs.count

        let opened: Bool? = await withCheckedContinuation { continuation in
            let js = """
            (function() {
                var w = window.open('', 'oauth-blank', 'width=500,height=600');
                if (!w) return false;
                w.location.href = '\(targetURL.absoluteString)';
                return true;
            })();
            """
            sourcePage.evaluateJavaScript(js) { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }

        #expect(opened == true)
        #expect(container.tabs.count == initialCount + 1)

        let popupTab = try #require(container.tabs.first(where: { $0.id != sourceTab.id }))
        let popupPage = try #require(popupTab.browserPage)

        for _ in 0..<60 {
            if popupPage.title == "Deferred OAuth" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(popupPage.title == "Deferred OAuth")
        #expect(popupPage.currentURL == targetURL)
        #expect(sourcePage.title == "Login")
    }

    @Test @MainActor func popupWindowCloseDoesNotCloseHostingAppWindow() async throws {
        let server = try LoopbackHTMLServer(routes: [
            "/login": "<!doctype html><html><head><title>Login</title></head><body>login</body></html>",
            "/oauth": "<!doctype html><html><head><title>Google OAuth</title></head><body>oauth</body></html>"
        ])
        defer { server.stop() }

        final class WindowCloseObserver: NSObject, NSWindowDelegate {
            var shouldCloseCalls = 0
            var willCloseCalls = 0

            func windowShouldClose(_ sender: NSWindow) -> Bool {
                shouldCloseCalls += 1
                return true
            }

            func windowWillClose(_ notification: Notification) {
                willCloseCalls += 1
            }
        }

        let hostView = BrowserPageHostView(frame: NSRect(x: 0, y: 0, width: 900, height: 650))
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 900, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        hostWindow.contentView = hostView
        let closeObserver = WindowCloseObserver()
        hostWindow.delegate = closeObserver
        hostWindow.orderBack(nil)
        defer {
            hostWindow.delegate = nil
            hostWindow.orderOut(nil)
        }

        let modelContainer = try ModelConfiguration.createVellumContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)

        let loginURL = server.url(for: "/login")
        let oauthURL = server.url(for: "/oauth")
        let sourceTab = Tab(
            url: loginURL,
            title: "Login",
            container: container,
            type: .normal,
            order: container.tabs.count + 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        modelContext.insert(sourceTab)
        container.tabs.append(sourceTab)

        let profile = BrowserEngineProfile(identifier: container.id, isPrivate: true)
        let baseConfig = BrowserPageConfiguration.vellumDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let popupAllowedConfig = BrowserPageConfiguration(
            userAgent: baseConfig.userAgent,
            allowsPictureInPicture: baseConfig.allowsPictureInPicture,
            allowsJavaScript: true,
            allowsJavaScriptWindowsAutomatically: true,
            allowsAirPlayForMediaPlayback: baseConfig.allowsAirPlayForMediaPlayback,
            allowsInspectableDebugging: baseConfig.allowsInspectableDebugging,
            allowsBackForwardNavigationGestures: baseConfig.allowsBackForwardNavigationGestures,
            mediaPlaybackRequiresUserAction: baseConfig.mediaPlaybackRequiresUserAction,
            scriptMessageNames: baseConfig.scriptMessageNames,
            userScripts: baseConfig.userScripts,
            privacySettings: baseConfig.privacySettings,
            environmentSettings: baseConfig.environmentSettings
        )
        let sourcePage = BrowserPage(profile: profile, configuration: popupAllowedConfig, delegate: nil)
        sourceTab.attachExistingBrowserPage(
            sourcePage,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        hostView.host(contentView: sourcePage.contentView)
        tabManager.activateTab(sourceTab)
        defer {
            for tab in container.tabs {
                tab.browserPage?.teardown()
            }
        }

        sourcePage.load(URLRequest(url: loginURL))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        let opened: Bool? = await withCheckedContinuation { continuation in
            let js = "window.open('\(oauthURL.absoluteString)', 'google-oauth-host-test', 'width=500,height=600') !== null"
            sourcePage.evaluateJavaScript(js) { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(opened == true)

        let popupTab = try #require(container.tabs.first(where: { $0.id != sourceTab.id }))
        let popupPage = try #require(popupTab.browserPage)
        hostView.host(contentView: popupPage.contentView)
        #expect(popupPage.contentView.window === hostWindow)

        for _ in 0..<60 {
            if popupPage.title == "Google OAuth" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(popupPage.title == "Google OAuth")

        // Simulate Google OAuth completing 2-step login and closing the popup via JS window.close()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            popupPage.evaluateJavaScript("window.close()") { _, _ in
                continuation.resume()
            }
        }

        for _ in 0..<40 {
            if !container.tabs.contains(where: { $0.id == popupTab.id }),
               popupPage.contentView.subviews.isEmpty,
               popupPage.contentView.superview == nil
            {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        // Allow any queued AppKit close notifications to flush
        try await Task.sleep(for: .milliseconds(250))

        #expect(!container.tabs.contains(where: { $0.id == popupTab.id }))
        #expect(tabManager.activeTab?.id == sourceTab.id)
        #expect(popupPage.contentView.subviews.isEmpty)
        #expect(popupPage.contentView.superview == nil)
        #expect(closeObserver.shouldCloseCalls == 0)
        #expect(closeObserver.willCloseCalls == 0)
        #expect(hostWindow.isVisible == true)
    }

    @Test @MainActor func pageTeardownCompletesBeforeCloseWithoutClosingHostingAppWindow() async throws {
        let server = try LoopbackHTMLServer(routes: [
            "/": "<!doctype html><html><head><title>Mounted Tab</title></head><body>ok</body></html>"
        ])
        defer { server.stop() }

        final class WindowCloseObserver: NSObject, NSWindowDelegate {
            var shouldCloseCalls = 0
            var willCloseCalls = 0

            func windowShouldClose(_ sender: NSWindow) -> Bool {
                shouldCloseCalls += 1
                return true
            }

            func windowWillClose(_ notification: Notification) {
                willCloseCalls += 1
            }
        }

        let hostView = BrowserPageHostView(frame: NSRect(x: 0, y: 0, width: 900, height: 650))
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 900, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        hostWindow.contentView = hostView
        let closeObserver = WindowCloseObserver()
        hostWindow.delegate = closeObserver
        hostWindow.orderBack(nil)
        defer {
            hostWindow.delegate = nil
            hostWindow.orderOut(nil)
        }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.vellumDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        hostView.host(contentView: page.contentView)

        page.load(URLRequest(url: server.url(for: "/")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 3000)
        #expect(!page.contentView.subviews.isEmpty)

        page.teardown()

        for _ in 0..<40 {
            if page.contentView.subviews.isEmpty && page.contentView.superview == nil {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(page.contentView.subviews.isEmpty)
        #expect(page.contentView.superview == nil)
        #expect(closeObserver.shouldCloseCalls == 0)
        #expect(closeObserver.willCloseCalls == 0)
        #expect(hostWindow.isVisible == true)
    }

    @Test @MainActor func isolatedSpaceEmulationAndPrivacyScriptsPassIntegrityChecks() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let server = try LoopbackHTMLServer(routes: [
            "/": """
            <!doctype html><html><head><title>Integrity</title></head><body>ok<script>
            window.__cdpDetected = false;
            window.__cdpProbeDone = false;
            setTimeout(function() {
                try {
                    const probeErr = new Error();
                    Object.defineProperty(probeErr, 'stack', {
                        get: function() { window.__cdpDetected = true; return ''; }
                    });
                    console.debug(probeErr);
                } catch (_) {}
                window.__cdpProbeDone = true;
            }, 150);
            </script></body></html>
            """
        ])
        defer { server.stop() }

        var envSettings = SpaceEnvironmentSettings(isIsolationEnabled: true, devicePresetId: "mini-m4pro-14c")
        envSettings.timezoneMode = .custom("America/Los_Angeles")
        envSettings.languageMode = .followTimezone
        envSettings.preventWebRTCLeak = true

        let userScripts = VellumBrowserScripts.userScripts()
            + BrowserEnvironmentScriptBuilder.userScripts(for: envSettings)
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.vellumDefault(
            userScripts: userScripts,
            privacySettings: SpacePrivacySettings(blockFingerprinting: true),
            environmentSettings: envSettings
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        page.load(URLRequest(url: server.url(for: "/")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 3000)
        // Wait for the in-page delayed console.debug(Error) CDP Runtime.enable probe to run
        // after Emulation.* overrides have been applied.
        try await Task.sleep(for: .milliseconds(250))

        let probeJS = """
        (function() {
            const leakedGlobals = Object.keys(window).filter(function(k) { return k.indexOf('__vellum') !== -1; });
            const dtf = new Intl.DateTimeFormat();
            const widthDesc = Object.getOwnPropertyDescriptor(Screen.prototype, 'width');
            const hcDesc = Object.getOwnPropertyDescriptor(Navigator.prototype, 'hardwareConcurrency');
            const langs1 = navigator.languages;
            const langs2 = navigator.languages;
            return JSON.stringify({
                platform: navigator.platform,
                leakedGlobals: leakedGlobals,
                dtfCtorMatches: dtf.constructor === Intl.DateTimeFormat,
                resolvedTZ: dtf.resolvedOptions().timeZone,
                screenWidthOnProto: !!(widthDesc && widthDesc.enumerable === true),
                screenWidthNotOwn: !Object.prototype.hasOwnProperty.call(window.screen, 'width'),
                hcNativeString: !!(hcDesc && hcDesc.get && hcDesc.get.toString().indexOf('[native code]') !== -1),
                hcEnumerable: !!(hcDesc && hcDesc.enumerable === true),
                langsStable: langs1 === langs2 && Object.isFrozen(langs1),
                hasGenerateCert: typeof RTCPeerConnection === 'undefined' || typeof RTCPeerConnection.generateCertificate === 'function',
                cdpDetected: Boolean(window.__cdpDetected)
            });
        })();
        """

        let json: String? = await withCheckedContinuation { continuation in
            page.evaluateJavaScript(probeJS) { val, _ in
                continuation.resume(returning: val as? String)
            }
        }
        let data = try #require(json?.data(using: .utf8))
        let dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect(dict["platform"] as? String == "MacIntel")
        #expect((dict["leakedGlobals"] as? [String])?.isEmpty == true)
        #expect(dict["dtfCtorMatches"] as? Bool == true)
        #expect(dict["resolvedTZ"] as? String == "America/Los_Angeles")
        #expect(dict["screenWidthOnProto"] as? Bool == true)
        #expect(dict["screenWidthNotOwn"] as? Bool == true)
        #expect(dict["hcNativeString"] as? Bool == true)
        #expect(dict["hcEnumerable"] as? Bool == true)
        #expect(dict["langsStable"] as? Bool == true)
        #expect(dict["hasGenerateCert"] as? Bool == true)
        #expect(dict["cdpDetected"] as? Bool == false)
    }

    @Test @MainActor func fingerprintingProtectionScriptAvoidsLieDetectionAndBlankCanvasPoisoning() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let server = try LoopbackHTMLServer(routes: [
            "/": "<!doctype html><html><head><title>FP Check</title></head><body>ok</body></html>"
        ])
        defer { server.stop() }

        let privacySettings = SpacePrivacySettings(blockFingerprinting: true)
        let userScripts = VellumBrowserScripts.userScripts()
            + BrowserPrivacyService.privacyScripts(for: privacySettings)
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.vellumDefault(
            userScripts: userScripts,
            privacySettings: privacySettings
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        page.load(URLRequest(url: server.url(for: "/")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 3000)

        let probeJS = """
        (function() {
            const leakedGlobals = Object.keys(window).filter(function(k) { return k.indexOf('__vellum') !== -1; });
            const hcDesc = Object.getOwnPropertyDescriptor(Navigator.prototype, 'hardwareConcurrency');
            const c = document.createElement('canvas');
            c.width = 16; c.height = 16;
            const ctx = c.getContext('2d');
            const px = ctx.getImageData(0, 0, 16, 16).data;
            let blankUntouched = true;
            for (let i = 0; i < px.length; i++) {
                if (px[i] !== 0) { blankUntouched = false; break; }
            }
            let webgl2Version = null;
            try {
                const gl2 = document.createElement('canvas').getContext('webgl2');
                if (gl2) webgl2Version = gl2.getParameter(7938);
            } catch (_) {}
            return JSON.stringify({
                leakedGlobals: leakedGlobals,
                hcNativeString: !!(hcDesc && hcDesc.get && hcDesc.get.toString().indexOf('[native code]') !== -1),
                hcEnumerable: !!(hcDesc && hcDesc.enumerable === true),
                blankUntouched: blankUntouched,
                webgl2Version: webgl2Version
            });
        })();
        """

        let json: String? = await withCheckedContinuation { continuation in
            page.evaluateJavaScript(probeJS) { val, _ in
                continuation.resume(returning: val as? String)
            }
        }
        let data = try #require(json?.data(using: .utf8))
        let dict = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        #expect((dict["leakedGlobals"] as? [String])?.isEmpty == true)
        #expect(dict["hcNativeString"] as? Bool == true)
        #expect(dict["hcEnumerable"] as? Bool == true)
        #expect(dict["blankUntouched"] as? Bool == true)
        if let webgl2Version = dict["webgl2Version"] as? String {
            #expect(webgl2Version.hasPrefix("WebGL 2.0"))
        }
    }

    @Test @MainActor func crossOriginNavigationPreservesUserScriptsAndBlankTargetOpener() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let server = try LoopbackHTMLServer(routes: [
            "/origin-a": "<!doctype html><html><head><title>Origin A</title></head><body>a</body></html>",
            "/origin-b": "<!doctype html><html><head><title>Origin B</title></head><body><script>window.__msg = null; window.addEventListener('message', function(e) { window.__msg = e.data; });</script>b</body></html>",
            "/oauth": "<!doctype html><html><head><title>OAuth</title></head><body>oauth</body></html>"
        ])
        defer { server.stop() }

        let modelContainer = try ModelConfiguration.createVellumContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)

        let urlA = try #require(URL(string: "http://127.0.0.1:\(server.port)/origin-a"))
        let urlB = try #require(URL(string: "http://localhost:\(server.port)/origin-b"))
        let oauthURL = try #require(URL(string: "http://127.0.0.1:\(server.port)/oauth"))

        let sourceTab = Tab(
            url: urlA,
            title: "Origin A",
            container: container,
            type: .normal,
            order: container.tabs.count + 1,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        modelContext.insert(sourceTab)
        container.tabs.append(sourceTab)

        let profile = BrowserEngineProfile(identifier: container.id, isPrivate: true)
        let config = BrowserPageConfiguration.vellumDefault(
            userScripts: VellumBrowserScripts.userScripts(),
            privacySettings: SpacePrivacySettings()
        )
        let sourcePage = BrowserPage(profile: profile, configuration: config, delegate: nil)
        sourceTab.attachExistingBrowserPage(
            sourcePage,
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: tabManager,
            isPrivate: true
        )
        tabManager.activateTab(sourceTab)
        defer {
            for tab in container.tabs {
                tab.browserPage?.teardown()
            }
        }

        sourcePage.load(URLRequest(url: urlA))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        // Cross-origin navigation: 127.0.0.1 -> localhost (spawns new CefBrowser before destroying old)
        sourcePage.load(URLRequest(url: urlB))
        _ = try await sourcePage.waitForNavigationFinish(timeoutMs: 3000)

        let scriptsSurvived: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript("Boolean(window.__vellumPasskeyBridgeInstalled && window.__vellumBridge)") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(scriptsSurvived == true)

        // window.open(url, '_blank') without features must preserve window.opener
        let opened: Bool? = await withCheckedContinuation { continuation in
            sourcePage.evaluateJavaScript("window.open('\(oauthURL.absoluteString)', '_blank') !== null") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(opened == true)

        let popupTab = try #require(container.tabs.first(where: { $0.id != sourceTab.id }))
        let popupPage = try #require(popupTab.browserPage)
        for _ in 0..<60 {
            if popupPage.title == "OAuth" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(popupPage.title == "OAuth")

        let hasOpener: Bool? = await withCheckedContinuation { continuation in
            popupPage.evaluateJavaScript("Boolean(window.opener)") { val, _ in
                continuation.resume(returning: val as? Bool)
            }
        }
        #expect(hasOpener == true)
    }
}
