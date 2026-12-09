import Foundation
import Network
import SwiftData
@testable import Lino
import Testing
@preconcurrency import WebKit

private final class PasswordTestLoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "lino.tests.password-loopback")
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
            case let .failed(error):
                startError = error
                ready.signal()
            default:
                break
            }
        }

        listener.newConnectionHandler = { [routes, queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let rawRequest = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = rawRequest.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
                let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let isJSON = path.hasPrefix("/api/")
                let body = routes[path] ?? (isJSON ? "{\"ok\":true}" : "<!doctype html><html><body>OK</body></html>")
                let contentType = isJSON ? "application/json; charset=utf-8" : "text/html; charset=utf-8"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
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

private final class AutofillCaptureDelegate: BrowserPageDelegate {
    let coordinator: PasswordAutofillCoordinator
    var receivedMessageNames: [String] = []

    init(coordinator: PasswordAutofillCoordinator) {
        self.coordinator = coordinator
    }

    func browserPage(
        _ page: BrowserPage,
        didReceiveAutofillMessage name: String,
        body: Any,
        frameURL: URL?,
        isMainFrame: Bool,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        receivedMessageNames.append(name)
        coordinator.handleAutofillMessage(
            name: name,
            body: body,
            frameURL: frameURL ?? page.currentURL,
            pageURL: page.currentURL,
            isMainFrame: isMainFrame,
            replyHandler: replyHandler
        )
    }
}

@Suite(.serialized)
struct PasswordAutofillTests {
    // MARK: - CSV Codec

    @Test func parsesChromeSafariBitwardenAndOnePasswordCSVFormats() throws {
        let chromeCSV = "\u{FEFF}name,url,username,password,note\nGitHub,https://github.com/login,alice@example.com,\"p@ss,word\"\"1\",work account\n"
        let chromeRecords = try PasswordCSVCodec.parse(chromeCSV)
        #expect(chromeRecords.count == 1)
        #expect(chromeRecords[0].urlString == "https://github.com/login")
        #expect(chromeRecords[0].username == "alice@example.com")
        #expect(chromeRecords[0].password == "p@ss,word\"1")
        #expect(chromeRecords[0].notes == "work account")

        let bitwardenCSV = "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n,,login,Example,\"line1\nline2\",,0,https://example.com,bob,secret123,\n,,note,Secure Note,ignore me,,,,,,"
        let bwRecords = try PasswordCSVCodec.parse(bitwardenCSV)
        #expect(bwRecords.count == 1)
        #expect(bwRecords[0].urlString == "https://example.com")
        #expect(bwRecords[0].username == "bob")
        #expect(bwRecords[0].password == "secret123")
        #expect(bwRecords[0].notes == "line1\nline2")

        let onePasswordCSV = "Title,Website,Username,Password,Notes\nNotion,notion.so,carol@example.com,hunter2,personal\n"
        let opRecords = try PasswordCSVCodec.parse(onePasswordCSV)
        #expect(opRecords.count == 1)
        #expect(opRecords[0].urlString == "notion.so")
        #expect(opRecords[0].username == "carol@example.com")
        #expect(opRecords[0].password == "hunter2")
    }

    @Test func serializesAndRoundTripsCSVWithSpecialCharacters() throws {
        let exported = [
            ExportedPasswordRecord(
                name: "example.com",
                url: "https://example.com",
                username: "alice,jr",
                password: "pa\"ss,word\nline2",
                note: "quoted \"note\""
            )
        ]

        let csv = PasswordCSVCodec.serialize(exported)
        let parsed = try PasswordCSVCodec.parse(csv)
        #expect(parsed.count == 1)
        #expect(parsed[0].urlString == "https://example.com")
        #expect(parsed[0].username == "alice,jr")
        #expect(parsed[0].password == "pa\"ss,word\nline2")
        #expect(parsed[0].notes == "quoted \"note\"")
    }

    @Test func rejectsEmptyOrInvalidHeaderCSV() {
        #expect(throws: PasswordCSVCodecError.emptyFile) {
            _ = try PasswordCSVCodec.parse("   \n  ")
        }
        #expect(throws: PasswordCSVCodecError.missingRequiredColumns) {
            _ = try PasswordCSVCodec.parse("foo,bar\n1,2\n")
        }
    }

    // MARK: - URL & Domain Normalization

    @Test func normalizesWebURLsAndRegistrableDomains() {
        #expect(PasswordManagerService.normalizeWebURL(from: "github.com")?.absoluteString == "https://github.com")
        #expect(PasswordManagerService.normalizeWebURL(from: "http://127.0.0.1:8080/login")?.absoluteString == "http://127.0.0.1:8080/login")
        #expect(PasswordManagerService.normalizeWebURL(from: "javascript:alert(1)") == nil)

        #expect(PasswordManagerService.registrableDomain(for: "accounts.google.com") == "google.com")
        #expect(PasswordManagerService.registrableDomain(for: "login.example.co.uk") == "example.co.uk")
        #expect(PasswordManagerService.registrableDomain(for: "127.0.0.1") == "127.0.0.1")
        #expect(PasswordManagerService.registrableDomain(for: "localhost") == "localhost")
    }

    // MARK: - 5-Minute Unlock Session Cache

    @Test func cachesAuthenticationForFiveMinutesAndInvalidatesOnLock() async {
        let service = PasswordManagerService(
            serviceName: "com.vellumbrowser.tests.auth.\(UUID().uuidString)",
            preload: false
        )
        var currentDate = Date(timeIntervalSince1970: 1_700_000_000)
        var promptCount = 0

        service.nowProvider = { currentDate }
        service.unlockSessionDuration = 300
        service.authenticationEvaluator = { _ in
            promptCount += 1
            return true
        }

        let first = await service.authenticate(reason: "Unlock 1")
        #expect(first == true)
        #expect(promptCount == 1)
        #expect(service.hasActiveUnlockSession == true)

        currentDate = currentDate.addingTimeInterval(120)
        let second = await service.authenticate(reason: "Unlock 2")
        #expect(second == true)
        #expect(promptCount == 1)

        currentDate = currentDate.addingTimeInterval(301)
        #expect(service.hasActiveUnlockSession == false)
        let third = await service.authenticate(reason: "Unlock 3")
        #expect(third == true)
        #expect(promptCount == 2)

        service.lockSession()
        #expect(service.hasActiveUnlockSession == false)
        let fourth = await service.authenticate(reason: "Unlock 4")
        #expect(fourth == true)
        #expect(promptCount == 3)
    }

    // MARK: - Isolated Keychain CRUD, Space Isolation, and CSV Import/Export

    @Test func keychainsCRUDAndSpaceIsolationAndCSVImportExport() throws {
        let serviceName = "com.vellumbrowser.tests.vault.\(UUID().uuidString)"
        let service = PasswordManagerService(serviceName: serviceName, preload: false)
        let spaceA = UUID()
        let spaceB = UUID()

        defer {
            for entry in service.entries(for: nil) {
                try? service.delete(entry)
            }
        }

        let githubURL = try #require(URL(string: "https://github.com/login"))
        let subdomainURL = try #require(URL(string: "https://gist.github.com/"))

        try service.upsertCredential(
            for: githubURL,
            username: "alice@example.com",
            password: "initial-password-123",
            notes: "primary",
            containerID: spaceA
        )

        let entriesA = service.entries(for: spaceA)
        let entriesB = service.entries(for: spaceB)
        #expect(entriesA.count == 1)
        #expect(entriesB.isEmpty)
        #expect(service.entries(for: nil).count == 1)

        let entry = try #require(entriesA.first)
        #expect(try service.revealPassword(for: entry) == "initial-password-123")
        #expect(entry.notes == "primary")

        // Registrable domain matching within the same Space on HTTPS
        #expect(service.matchingEntries(for: subdomainURL, containerID: spaceA).count == 1)
        #expect(service.matchingEntries(for: subdomainURL, containerID: spaceB).isEmpty)

        // Edit existing credential
        try service.updateCredential(
            entry,
            url: try #require(URL(string: "https://github.com")),
            username: "alice+updated@example.com",
            password: "updated-password-456",
            notes: "updated note",
            containerID: spaceB
        )
        #expect(service.entries(for: spaceA).isEmpty)
        #expect(service.entries(for: spaceB).count == 1)
        let updatedEntry = try #require(service.entries(for: spaceB).first)
        #expect(updatedEntry.username == "alice+updated@example.com")
        #expect(try service.revealPassword(for: updatedEntry) == "updated-password-456")
        #expect(updatedEntry.notes == "updated note")

        // CSV import & export
        let importRecords = [
            ImportedPasswordRecord(urlString: "https://github.com", username: "alice+updated@example.com", password: "imported-password-789", notes: nil),
            ImportedPasswordRecord(urlString: "example.com", username: "bob", password: "bob-password", notes: "work"),
            ImportedPasswordRecord(urlString: "not a valid :::", username: "bad", password: "bad", notes: nil),
            ImportedPasswordRecord(urlString: "https://empty.example", username: "empty", password: "", notes: nil)
        ]
        let importResult = try service.importCredentials(importRecords, into: spaceB)
        #expect(importResult == PasswordImportResult(addedCount: 1, updatedCount: 1, skippedCount: 2))

        let exportedCSV = try service.exportCSV(for: spaceB)
        let reparsed = try PasswordCSVCodec.parse(exportedCSV)
        #expect(reparsed.count == 2)
        #expect(reparsed.contains(where: { $0.username == "bob" && $0.password == "bob-password" }))
        #expect(reparsed.contains(where: { $0.username == "alice+updated@example.com" && $0.password == "imported-password-789" }))
    }

    // MARK: - DuckDuckGo Script Builder & Secret Verification

    @Test func buildsDuckDuckGoAutofillScriptWithoutRemainingPlaceholders() throws {
        let secret = "test-secret-\(UUID().uuidString)"
        let script = try #require(
            DuckDuckGoAutofillScriptBuilder.buildScript(
                secret: secret,
                languageCode: "zh",
                isEnabled: true,
                isAutofillEnabled: true,
                isSaveEnabled: true
            )
        )

        #expect(script.contains(secret))
        #expect(!script.contains("PLACEHOLDER_SECRET"))
        #expect(!script.contains("// INJECT isApp HERE"))
        #expect(!script.contains("// INJECT supportsTopFrame HERE"))
        #expect(!script.contains("// INJECT hasModernWebkitAPI HERE"))
        #expect(!script.contains("// INJECT contentScope HERE"))
        #expect(!script.contains("// INJECT userPreferences HERE"))

        // Verify runtime performance patches applied cleanly to the bundled autofill script
        #expect(!script.contains("if (trigger !== \"pointerdown\")"))
        #expect(script.contains("const ins = addedNode.getElementsByTagName(\"input\");"))
        #expect(script.contains("if (outgoing.length > 0) this.enqueue(outgoing);"))
        #expect(script.contains("}, 120);"))
        #expect(script.contains("if (forms.size === 0) return;"))
        #expect(script.contains("if (!(event.target instanceof HTMLInputElement) && !event.target.shadowRoot) return;"))
        #expect(script.contains("function __linoBootAutofill()"))
        #expect(script.contains("function __linoIsLoginishInput(el)"))
        #expect(!script.contains("if (t.tagName === 'INPUT' || t.shadowRoot)"))

        let loader = DuckDuckGoAutofillScriptBuilder.buildLoaderScript(secret: secret)
        #expect(loader.utf8.count < 4096)
        #expect(loader.contains(DuckDuckGoAutofillScriptBuilder.runtimeRequestMessageName))
        #expect(loader.contains(secret))
        #expect(loader.contains("function isLoginishInput(el)"))
        #expect(loader.contains(#"document.querySelector('input[type="password"]')"#))
        #expect(loader.contains("protocol !== 'http:'"))
        #expect(!loader.contains("if (t.tagName === 'INPUT' || t.shadowRoot)"))

        // Second call with a different secret uses the cached split template cleanly
        let secret2 = "test-secret-2-\(UUID().uuidString)"
        let script2 = try #require(
            DuckDuckGoAutofillScriptBuilder.buildScript(
                secret: secret2,
                languageCode: "zh",
                isEnabled: true,
                isAutofillEnabled: true,
                isSaveEnabled: true
            )
        )
        #expect(script2.contains(secret2))
        #expect(!script2.contains(secret))
        #expect(!script2.contains("PLACEHOLDER_SECRET"))

        #expect(DuckDuckGoAutofillScriptBuilder.verifySecret(
            in: ["messageHandling": ["secret": secret]],
            expectedSecret: secret
        ))
        #expect(!DuckDuckGoAutofillScriptBuilder.verifySecret(
            in: ["messageHandling": ["secret": "wrong"]],
            expectedSecret: secret
        ))
        #expect(!DuckDuckGoAutofillScriptBuilder.verifySecret(in: [:], expectedSecret: secret))
    }

    // MARK: - Two-Step Login Stitching & Non-Blocking Save State

    @Test @MainActor func stitchesTwoStepLoginAndTriggersSavePopoverState() throws {
        let service = PasswordManagerService(
            serviceName: "com.vellumbrowser.tests.twostep.\(UUID().uuidString)",
            preload: false
        )
        defer {
            for entry in service.entries(for: nil) {
                try? service.delete(entry)
            }
        }

        let (tab, _) = try makeTestTab()
        let coordinator = PasswordAutofillCoordinator(tab: tab, passwordManager: service)
        tab.passwordCoordinator = coordinator

        let step1URL = try #require(URL(string: "https://accounts.example.com/signin/identifier"))
        let step2URL = try #require(URL(string: "https://accounts.example.com/signin/challenge/pwd"))

        // Step 1: partial save with username only
        coordinator.handleStoreFormData(
            ["credentials": ["username": "alice@example.com"], "trigger": "partialSave"],
            effectiveURL: step1URL
        )
        #expect(tab.pendingPasswordSave == nil)

        // Step 2: password-only submit on same registrable domain
        coordinator.handleStoreFormData(
            ["credentials": ["password": "SuperSecret!42"], "trigger": "formSubmission"],
            effectiveURL: step2URL
        )
        let pending = try #require(tab.pendingPasswordSave)
        #expect(pending.username == "alice@example.com")
        #expect(pending.password == "SuperSecret!42")
        #expect(pending.isUpdate == false)
        #expect(tab.isPasswordSavePopoverPresented == true)

        // Commit save with edited username
        let commitResult = coordinator.commitPendingSave(username: "alice.edited@example.com", password: "SuperSecret!42")
        if case let .failure(error) = commitResult {
            Issue.record("Expected commitPendingSave to succeed, got error: \(error)")
        }
        #expect(tab.pendingPasswordSave == nil)
        #expect(service.matchingEntries(for: step2URL, containerID: tab.container.id).first?.username == "alice.edited@example.com")

        // Same password again should NOT re-prompt
        coordinator.handleStoreFormData(
            ["credentials": ["username": "alice.edited@example.com", "password": "SuperSecret!42"]],
            effectiveURL: step2URL
        )
        #expect(tab.pendingPasswordSave == nil)

        // New password should prompt with isUpdate == true
        coordinator.handleStoreFormData(
            ["credentials": ["username": "alice.edited@example.com", "password": "NewSecret!99"]],
            effectiveURL: step2URL
        )
        #expect(tab.pendingPasswordSave?.isUpdate == true)
    }

    // MARK: - Live WKWebView + DuckDuckGo Autofill End-to-End Integration Tests

    @Test @MainActor func capturesStandardFormAndSPALoginSubmissionsInLiveWKWebView() async throws {
        let standardLoginHTML = """
        <!doctype html>
        <html>
        <body>
            <form id="login-form" action="/done" method="get">
                <input id="user" name="username" type="email" autocomplete="username" />
                <input id="pass" name="password" type="password" autocomplete="current-password" />
                <button id="submit-btn" type="submit">Sign In</button>
            </form>
        </body>
        </html>
        """

        let spaLoginHTML = """
        <!doctype html>
        <html>
        <body>
            <div id="spa-login">
                <input id="spa-user" name="email" type="email" placeholder="Email" autocomplete="username" />
                <input id="spa-pass" name="password" type="password" placeholder="Password" autocomplete="current-password" />
                <button id="spa-btn" type="button" onclick="fetch('/api/login', { method: 'POST' })">Sign in</button>
            </div>
        </body>
        </html>
        """

        let server = try PasswordTestLoopbackServer(routes: [
            "/login": standardLoginHTML,
            "/spa": spaLoginHTML,
            "/done": "<!doctype html><html><body>Logged in</body></html>",
            "/api/login": "{\"ok\":true}"
        ])
        defer { server.stop() }

        let service = PasswordManagerService(
            serviceName: "com.vellumbrowser.tests.e2e.\(UUID().uuidString)",
            preload: false
        )
        defer {
            for entry in service.entries(for: nil) {
                try? service.delete(entry)
            }
        }

        let (tab, _) = try makeTestTab()
        let coordinator = PasswordAutofillCoordinator(tab: tab, passwordManager: service)
        tab.passwordCoordinator = coordinator
        let delegate = AutofillCaptureDelegate(coordinator: coordinator)

        let profile = BrowserEngine.shared.makeProfile(identifier: UUID(), isPrivate: false)
        let page = BrowserPage(
            profile: profile,
            configuration: BrowserPageConfiguration.linoDefault(
                userScripts: LinoBrowserScripts.userScripts(),
                privacySettings: SpacePrivacySettings(),
                environmentSettings: SpaceEnvironmentSettings()
            ),
            delegate: delegate,
            initialURL: server.url(for: "/login")
        )
        let hostWindow = NSWindow(
            contentRect: NSRect(x: -2000, y: -2000, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        page.contentView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        hostWindow.contentView = page.contentView
        hostWindow.orderBack(nil)
        tab.browserPage = page
        defer {
            page.teardown()
            hostWindow.orderOut(nil)
        }

        let activateAutofillVisibility: () async throws -> Void = {
            _ = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                page.evaluateAutofillJavaScript("""
                (function() {
                    if (document.visibilityState !== 'visible') {
                        Object.defineProperty(document, 'visibilityState', {
                            get: function() { return 'visible'; },
                            configurable: true
                        });
                        document.dispatchEvent(new Event('visibilitychange'));
                    }
                })();
                """) { _, error in
                    if let error { cont.resume(throwing: error) } else { cont.resume(returning: ()) }
                }
            }
        }

        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()

        let initialized = await waitUntil(timeoutSeconds: 4.0) {
            delegate.receivedMessageNames.contains("getRuntimeConfiguration")
        }
        #expect(initialized, "Expected DuckDuckGo Autofill to call getRuntimeConfiguration; got: \(delegate.receivedMessageNames)")
        try await Task.sleep(nanoseconds: 500_000_000)

        let visState = try await page.callPageJavaScript("return { secure: window.isSecureContext };") as? [String: Any]
        #expect(visState?["secure"] as? Bool == true)

        // 1) Standard HTML form submit
        _ = try await page.callPageJavaScript("""
        const u = document.getElementById('user');
        const p = document.getElementById('pass');
        u.focus(); u.value = 'form-user@example.com'; u.dispatchEvent(new Event('input', { bubbles: true }));
        p.focus(); p.value = 'FormPass!123'; p.dispatchEvent(new Event('input', { bubbles: true }));
        document.getElementById('submit-btn').click();
        return true;
        """)

        let capturedStandard = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "FormPass!123"
        }
        #expect(capturedStandard)
        #expect(tab.pendingPasswordSave?.username == "form-user@example.com")

        // Commit save and verify live autofill back into /login
        let commitResult = coordinator.commitPendingSave(username: "form-user@example.com", password: "FormPass!123")
        if case let .failure(error) = commitResult {
            Issue.record("Expected commitPendingSave to succeed, got \(error)")
        }

        page.load(URLRequest(url: server.url(for: "/login")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const p = document.getElementById('pass');
        p.focus();
        p.click();
        return true;
        """)

        let overlayShown = await waitUntil(timeoutSeconds: 4.0) {
            tab.passwordOverlayState != nil
        }
        #expect(overlayShown)
        if let overlay = tab.passwordOverlayState,
           let savedEntry = overlay.savedPasswordEntries.first
        {
            coordinator.autofill(savedEntry, for: overlay)
            let filled = await waitUntil(timeoutSeconds: 4.0) {
                tab.passwordOverlayState == nil
            }
            #expect(filled)
            var domValues: [String: Any]?
            let fillDeadline = Date().addingTimeInterval(2.5)
            while Date() < fillDeadline {
                domValues = try await page.callPageJavaScript("""
                return {
                    user: document.getElementById('user').value,
                    pass: document.getElementById('pass').value
                };
                """) as? [String: Any]
                if (domValues?["user"] as? String) == "form-user@example.com",
                   (domValues?["pass"] as? String) == "FormPass!123"
                {
                    break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            #expect(domValues?["user"] as? String == "form-user@example.com")
            #expect(domValues?["pass"] as? String == "FormPass!123")
        }

        // 2) SPA fetch login without native <form> submit
        coordinator.dismissPendingSave()
        page.load(URLRequest(url: server.url(for: "/spa")))
        _ = try await page.waitForNavigationFinish(timeoutMs: 8000)
        try await activateAutofillVisibility()
        try await Task.sleep(nanoseconds: 700_000_000)

        _ = try await page.callPageJavaScript("""
        const u = document.getElementById('spa-user');
        const p = document.getElementById('spa-pass');
        u.focus(); u.value = 'spa-user@example.com'; u.dispatchEvent(new Event('input', { bubbles: true }));
        p.focus(); p.value = 'SpaPass!456'; p.dispatchEvent(new Event('input', { bubbles: true }));
        const btn = document.getElementById('spa-btn');
        btn.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true }));
        btn.click();
        return true;
        """)

        let capturedSPA = await waitUntil(timeoutSeconds: 4.0) {
            tab.pendingPasswordSave?.password == "SpaPass!456"
        }
        #expect(capturedSPA)
        #expect(tab.pendingPasswordSave?.username == "spa-user@example.com")
    }

    // MARK: - Helpers

    @MainActor
    private func makeTestTab() throws -> (Tab, ModelContainer) {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )
        let container = try #require(tabManager.activeContainer)
        let tab = Tab(
            url: URL(string: "https://example.com")!,
            title: "Test",
            container: container,
            order: 0,
            tabManager: tabManager,
            isPrivate: false
        )
        return (tab, modelContainer)
    }

    @MainActor
    private func waitUntil(timeoutSeconds: Double, condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }
}
