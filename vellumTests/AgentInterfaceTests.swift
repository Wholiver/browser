import Foundation
@testable import Vellum
import Testing

struct AgentInterfaceTests {
    @Test func snapshotDifferFormatsCompactDSLAndIncrementalDiff() {
        let prev = AgentPageSnapshot(
            tabShortID: "t_1a2b",
            url: "https://example.com/login",
            title: "Login",
            width: 1280,
            height: 800,
            scrollY: 0,
            scrollHeight: 800,
            belowFoldCount: 2,
            nodes: [
                AgentSnapshotNode(ref: "e1", role: "inp", name: "Email", type: "email", value: ""),
                AgentSnapshotNode(ref: "e2", role: "inp", name: "Password", type: "password", value: ""),
                AgentSnapshotNode(ref: "e3", role: "btn", name: "Sign in"),
                AgentSnapshotNode(ref: "e4", role: "chk", name: "Remember", checked: false),
                AgentSnapshotNode(ref: "e5", role: "lnk", name: "Help", href: "/help")
            ]
        )

        let fullText = AgentSnapshotDiffer.formatFull(prev)
        #expect(fullText.contains("@tab t_1a2b | Login | https://example.com/login"))
        #expect(fullText.contains("e1 inp[email] \"Email\""))
        #expect(!fullText.contains("checked=false"))
        #expect(fullText.contains("+2 below fold"))

        // Small update: e1 value changed, e4 checked, e6 added
        let curr = AgentPageSnapshot(
            tabShortID: "t_1a2b",
            url: "https://example.com/login",
            title: "Login",
            width: 1280,
            height: 800,
            scrollY: 0,
            scrollHeight: 800,
            belowFoldCount: 0,
            nodes: [
                AgentSnapshotNode(ref: "e1", role: "inp", name: "Email", type: "email", value: "a@b.com"),
                AgentSnapshotNode(ref: "e2", role: "inp", name: "Password", type: "password", value: ""),
                AgentSnapshotNode(ref: "e3", role: "btn", name: "Sign in"),
                AgentSnapshotNode(ref: "e4", role: "chk", name: "Remember", checked: true),
                AgentSnapshotNode(ref: "e5", role: "lnk", name: "Help", href: "/help"),
                AgentSnapshotNode(ref: "e6", role: "alrt", name: "Check email")
            ]
        )

        let diffText = AgentSnapshotDiffer.formatDiff(previous: prev, current: curr, headerPrefix: "ok 12ms (1 step)")
        #expect(diffText.contains("ok 12ms (1 step) | url unchanged"))
        #expect(diffText.contains("~e1 =\"a@b.com\""))
        #expect(diffText.contains("~e4 checked"))
        #expect(diffText.contains("+e6 alrt \"Check email\""))
        #expect(!diffText.contains("e2 inp"))
        #expect(!diffText.contains("e3 btn"))
    }

    @Test func snapshotDifferFallsBackToFullSnapshotOnURLChange() {
        let prev = AgentPageSnapshot(
            tabShortID: "t_1a2b",
            url: "https://example.com/a",
            title: "A",
            width: 1280,
            height: 800,
            scrollY: 0,
            scrollHeight: 800,
            belowFoldCount: 0,
            nodes: [AgentSnapshotNode(ref: "e1", role: "btn", name: "Go")]
        )
        let curr = AgentPageSnapshot(
            tabShortID: "t_1a2b",
            url: "https://example.com/b",
            title: "B",
            width: 1280,
            height: 800,
            scrollY: 0,
            scrollHeight: 800,
            belowFoldCount: 0,
            nodes: [AgentSnapshotNode(ref: "e1", role: "hdg", name: "Welcome")]
        )

        let diffText = AgentSnapshotDiffer.formatDiff(previous: prev, current: curr, headerPrefix: "ok 10ms (1 step)")
        #expect(diffText.contains("url changed"))
        #expect(diffText.contains("@tab t_1a2b | B | https://example.com/b"))
        #expect(diffText.contains("e1 hdg \"Welcome\""))
    }

    @Test @MainActor func defaultSpaceModeResolvesAskActiveAndSpecific() {
        let s1 = UUID()
        let s2 = UUID()

        // Single space auto-connects even in .ask mode
        #expect(AgentBrowserCoordinator.resolveDefaultSpaceID(mode: .ask, availableIDs: [s1], activeSpaceID: s1) == s1)
        // Multiple spaces in .ask mode returns nil (SPACE_REQUIRED)
        #expect(AgentBrowserCoordinator.resolveDefaultSpaceID(mode: .ask, availableIDs: [s1, s2], activeSpaceID: s2) == nil)
        // .active follows active space
        #expect(AgentBrowserCoordinator.resolveDefaultSpaceID(mode: .active, availableIDs: [s1, s2], activeSpaceID: s2) == s2)
        // .specific selects the configured space
        #expect(AgentBrowserCoordinator.resolveDefaultSpaceID(mode: .specific(s1), availableIDs: [s1, s2], activeSpaceID: s2) == s1)

        // Storage round-trip
        #expect(AgentDefaultSpaceMode(rawStorageValue: AgentDefaultSpaceMode.ask.rawStorageValue) == .ask)
        #expect(AgentDefaultSpaceMode(rawStorageValue: AgentDefaultSpaceMode.active.rawStorageValue) == .active)
        #expect(AgentDefaultSpaceMode(rawStorageValue: AgentDefaultSpaceMode.specific(s1).rawStorageValue) == .specific(s1))
    }

    @Test @MainActor func activityTrackerEnforcesShortProtectionTTLAndWebViewCap() {
        #expect(AgentActivityTracker.protectionDuration == 120)
        #expect(AgentActivityTracker.maxLiveAgentWebViews == 3)

        let tracker = AgentActivityTracker.shared
        let tabID = UUID()
        let t0 = Date()
        tracker.markTabActive(tabID, now: t0)
        #expect(tracker.isTabProtectedFromEviction(tabID, now: t0.addingTimeInterval(60)) == true)
        #expect(tracker.isTabProtectedFromEviction(tabID, now: t0.addingTimeInterval(121)) == false)
    }

    @Test @MainActor func mcpHandlerExposesExactlySixCompactTools() async {
        let initResp = await AgentMCPHandler.shared.handleJSONRPC([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize"
        ])
        let initResult = initResp?["result"] as? [String: Any]
        #expect(initResult?["protocolVersion"] as? String == "2025-03-26")

        let listResp = await AgentMCPHandler.shared.handleJSONRPC([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/list"
        ])
        let result = listResp?["result"] as? [String: Any]
        let tools = result?["tools"] as? [[String: Any]] ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })

        #expect(tools.count == 6)
        #expect(names == ["vellum_space", "vellum_tab", "vellum_nav", "vellum_observe", "vellum_act", "vellum_eval"])
    }

    @Test @MainActor func agentRuntimeV2MaintainsStableRefsAndExecAndSnapAndPaginatedRead() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.vellumDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        let html = """
        <!doctype html>
        <html>
          <head><title>Agent Test Page</title></head>
          <body>
            <main id="root">
              <h1>Sign In</h1>
              <label for="user">Username</label>
              <input id="user" type="text" />
              <button id="submit" onclick="document.getElementById('status').textContent='Signed in as ' + document.getElementById('user').value">Submit</button>
              <a id="docs" href="/docs">Docs</a>
              <div id="status" role="alert"></div>
              <div style="display:none"><button>Hidden Button</button></div>
              <p>Welcome to Vellum Agent testing environment with extra content for pagination checks.</p>
            </main>
          </body>
        </html>
        """
        let encoded = html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let dataURL = try #require(URL(string: "data:text/html;charset=utf-8,\(encoded)"))
        page.ensureOffscreenViewportIfNeeded(size: CGSize(width: 1280, height: 800))
        page.load(URLRequest(url: dataURL))
        _ = try await page.waitForNavigationFinish(timeoutMs: 5000)

        let runtimeURL = Bundle.main.url(forResource: "agent-runtime", withExtension: "js")
        #expect(runtimeURL != nil)
        let runtimeSource = try String(contentsOf: runtimeURL!, encoding: .utf8)

        _ = try await page.callAgentJavaScript(runtimeSource)

        let snap1Raw = try await page.callAgentJavaScript(
            "return window.__vellumAgent.snap({ viewport: true });"
        ) as? [String: Any]
        let snap1 = try #require(AgentPageSnapshot(tabShortID: "t_test", dictionary: snap1Raw ?? [:]))
        let hasUserInput = snap1.nodes.contains { $0.role == "inp" && $0.name == "Username" }
        let hasSubmitBtn = snap1.nodes.contains { $0.role == "btn" && $0.name == "Submit" }
        let hasHiddenBtn = snap1.nodes.contains { $0.name == "Hidden Button" }
        #expect(hasUserInput)
        #expect(hasSubmitBtn)
        #expect(!hasHiddenBtn)

        let userRef1 = try #require(snap1.nodes.first(where: { $0.name == "Username" })?.ref)
        let btnRef1 = try #require(snap1.nodes.first(where: { $0.name == "Submit" })?.ref)

        // Prepend a new banner button at the top of <main> and re-snap:
        // Stable WeakMap refs must preserve userRef1 and btnRef1 so diff stays tiny!
        _ = try await page.callPageJavaScript(
            """
            const btn = document.createElement('button');
            btn.textContent = 'Dismiss Banner';
            document.getElementById('root').prepend(btn);
            return true;
            """
        )

        let snap2Raw = try await page.callAgentJavaScript(
            "return window.__vellumAgent.snap({ viewport: true });"
        ) as? [String: Any]
        let snap2 = try #require(AgentPageSnapshot(tabShortID: "t_test", dictionary: snap2Raw ?? [:]))
        #expect(snap2.nodes.first(where: { $0.name == "Username" })?.ref == userRef1)
        #expect(snap2.nodes.first(where: { $0.name == "Submit" })?.ref == btnRef1)

        let bannerDiff = AgentSnapshotDiffer.formatDiff(previous: snap1, current: snap2)
        #expect(bannerDiff.contains("Dismiss Banner"))
        #expect(!bannerDiff.contains("major update"))
        #expect(!bannerDiff.contains("Submit"))

        // Fused execAndSnap executes fill + click and returns updated snap in 1 JS round-trip
        let fusedRaw = try await page.callAgentJavaScript(
            "return await window.__vellumAgent.execAndSnap(steps, { viewport: true });",
            arguments: [
                "steps": [
                    ["op": "fill", "ref": userRef1, "text": "alice"],
                    ["op": "click", "ref": btnRef1]
                ]
            ]
        ) as? [String: Any]
        let batchRes = fusedRaw?["batch"] as? [String: Any]
        let snap3Raw = fusedRaw?["snap"] as? [String: Any]
        #expect(batchRes?["ok"] as? Bool == true)
        #expect(batchRes?["executed"] as? Int == 2)
        let snap3 = try #require(AgentPageSnapshot(tabShortID: "t_test", dictionary: snap3Raw ?? [:]))
        let hasSignedInAlert = snap3.nodes.contains { $0.role == "alrt" && $0.name == "Signed in as alice" }
        #expect(hasSignedInAlert)

        // Read omits links by default, includes links when requested, and supports offset pagination
        let readNoLinks = try await page.callAgentJavaScript(
            "return window.__vellumAgent.read({ maxChars: 2000, includeLinks: false });"
        ) as? [String: Any]
        let textNoLinks = readNoLinks?["text"] as? String ?? ""
        #expect(textNoLinks.contains("# Sign In"))
        #expect(textNoLinks.contains("Signed in as alice"))
        #expect(!textNoLinks.contains("](/docs)"))

        let readWithLinks = try await page.callAgentJavaScript(
            "return window.__vellumAgent.read({ maxChars: 2000, includeLinks: true });"
        ) as? [String: Any]
        let textWithLinks = readWithLinks?["text"] as? String ?? ""
        #expect(textWithLinks.contains("[Docs](/docs)"))

        let readPaged = try await page.callAgentJavaScript(
            "return window.__vellumAgent.read({ maxChars: 40, offset: 0 });"
        ) as? [String: Any]
        #expect(readPaged?["truncated"] as? Bool == true)
        let nextOffset = readPaged?["nextOffset"] as? Int ?? 0
        #expect(nextOffset == 40)
        let readPage2 = try await page.callAgentJavaScript(
            "return window.__vellumAgent.read({ maxChars: 200, offset: off });",
            arguments: ["off": nextOffset]
        ) as? [String: Any]
        #expect((readPage2?["text"] as? String ?? "").contains("testing environment"))
    }
}
