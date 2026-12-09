import AppKit
import Foundation
@testable import Lino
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
        #expect(names == ["lino_space", "lino_tab", "lino_nav", "lino_observe", "lino_act", "lino_eval"])

        let navTool = try? #require(tools.first(where: { ($0["name"] as? String) == "lino_nav" }))
        let navSchema = navTool?["inputSchema"] as? [String: Any]
        let navProps = navSchema?["properties"] as? [String: Any]
        #expect(navProps?["text"] != nil)
    }

    @Test @MainActor func agentRuntimeV2MaintainsStableRefsAndExecAndSnapAndPaginatedRead() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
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
              <p>Welcome to Lino Agent testing environment with extra content for pagination checks.</p>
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
            "return window.__linoAgent.snap({ viewport: true });"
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
            "return window.__linoAgent.snap({ viewport: true });"
        ) as? [String: Any]
        let snap2 = try #require(AgentPageSnapshot(tabShortID: "t_test", dictionary: snap2Raw ?? [:]))
        #expect(snap2.nodes.first(where: { $0.name == "Username" })?.ref == userRef1)
        #expect(snap2.nodes.first(where: { $0.name == "Submit" })?.ref == btnRef1)

        let bannerDiff = AgentSnapshotDiffer.formatDiff(previous: snap1, current: snap2)
        #expect(bannerDiff.contains("Dismiss Banner"))
        #expect(!bannerDiff.contains("major update"))
        #expect(!bannerDiff.contains("Submit"))

        // Fused execAndSnap executes fill + click (including @ref prefix) and returns updated snap in 1 JS round-trip
        let fusedRaw = try await page.callAgentJavaScript(
            "return await window.__linoAgent.execAndSnap(steps, { viewport: true });",
            arguments: [
                "steps": [
                    ["op": "fill", "ref": "@\(userRef1)", "text": "alice"],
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
            "return window.__linoAgent.read({ maxChars: 2000, includeLinks: false });"
        ) as? [String: Any]
        let textNoLinks = readNoLinks?["text"] as? String ?? ""
        #expect(textNoLinks.contains("# Sign In"))
        #expect(textNoLinks.contains("Signed in as alice"))
        #expect(!textNoLinks.contains("](/docs)"))

        let readWithLinks = try await page.callAgentJavaScript(
            "return window.__linoAgent.read({ maxChars: 2000, includeLinks: true });"
        ) as? [String: Any]
        let textWithLinks = readWithLinks?["text"] as? String ?? ""
        #expect(textWithLinks.contains("[Docs](/docs)"))

        let readPaged = try await page.callAgentJavaScript(
            "return window.__linoAgent.read({ maxChars: 40, offset: 0 });"
        ) as? [String: Any]
        #expect(readPaged?["truncated"] as? Bool == true)
        let nextOffset = readPaged?["nextOffset"] as? Int ?? 0
        #expect(nextOffset == 40)
        let readPage2 = try await page.callAgentJavaScript(
            "return window.__linoAgent.read({ maxChars: 200, offset: off });",
            arguments: ["off": nextOffset]
        ) as? [String: Any]
        #expect((readPage2?["text"] as? String ?? "").contains("testing environment"))
    }

    @Test @MainActor func edgeGlowViewIsHitTestTransparentAndConfiguresCornerMask() throws {
        let view = AgentEdgeGlowNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.updateCornerMask(radius: 13, roundTopCorners: false)

        #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil)
        let rootLayer = try #require(view.layer)
        #expect(rootLayer.sublayers?.count == 2)
        #expect(rootLayer.cornerRadius == 13)
        #expect(rootLayer.masksToBounds == true)
        #expect(rootLayer.maskedCorners == [.layerMinXMinYCorner, .layerMaxXMinYCorner])

        view.updateCornerMask(radius: 6, roundTopCorners: true)
        #expect(rootLayer.cornerRadius == 6)
        #expect(rootLayer.maskedCorners == [
            .layerMinXMinYCorner, .layerMaxXMinYCorner,
            .layerMinXMaxYCorner, .layerMaxXMaxYCorner
        ])
    }

    @Test @MainActor func activityTrackerUpdatesAndPreservesCursorCoordinates() {
        let tracker = AgentActivityTracker.shared
        let tabID = UUID()

        tracker.markTabActive(tabID)
        tracker.updateCursor(for: tabID, status: "Clicking…", point: CGPoint(x: 180, y: 240), isBusy: true)

        let first = tracker.cursorState(for: tabID)
        #expect(first?.status == "Clicking…")
        #expect(first?.point == CGPoint(x: 180, y: 240))
        #expect(first?.isBusy == true)

        // Updating status without a new point preserves the previous pointer coordinates
        tracker.updateCursor(for: tabID, status: "Reading…", point: nil, isBusy: true)
        let second = tracker.cursorState(for: tabID)
        #expect(second?.status == "Reading…")
        #expect(second?.point == CGPoint(x: 180, y: 240))

        tracker.handleTabWebViewDestroyed(tabID: tabID)
        #expect(tracker.cursorState(for: tabID) == nil)
    }

    @Test func cursorLayoutAnchorsTipAndFlipsTagNearViewportEdges() {
        let viewport = CGSize(width: 1200, height: 800)

        let center = AgentCursorLayout.resolve(target: CGPoint(x: 400, y: 300), in: viewport)
        #expect(center.tipPoint == CGPoint(x: 400, y: 300))
        #expect(center.flipsTagHorizontally == false)
        #expect(center.flipsTagVertically == false)

        let nearRightEdge = AgentCursorLayout.resolve(target: CGPoint(x: 1180, y: 300), in: viewport)
        #expect(nearRightEdge.tipPoint == CGPoint(x: 1180, y: 300))
        #expect(nearRightEdge.flipsTagHorizontally == true)
        #expect(nearRightEdge.flipsTagVertically == false)

        let nearBottomRight = AgentCursorLayout.resolve(target: CGPoint(x: 1250, y: 820), in: viewport)
        #expect(nearBottomRight.tipPoint == CGPoint(x: 1194, y: 794))
        #expect(nearBottomRight.flipsTagHorizontally == true)
        #expect(nearBottomRight.flipsTagVertically == true)
    }

    @Test func cursorDisplayLabelFormatsIdleAndBusyStates() {
        #expect(AgentCursorLayout.displayLabel(status: "Active", isBusy: false, reduceMotion: false) == "Agent")
        #expect(AgentCursorLayout.displayLabel(status: "Clicking…", isBusy: true, reduceMotion: false) == "Clicking")
        #expect(AgentCursorLayout.displayLabel(status: "Clicking…", isBusy: true, reduceMotion: true) == "Clicking…")
        #expect(AgentCursorLayout.displayLabel(status: "Reading...", isBusy: true, reduceMotion: false) == "Reading")
    }

    @Test @MainActor func disconnectTabInvokesMatchingSessionsAndClearsActiveState() {
        let tracker = AgentActivityTracker.shared
        let tabID = UUID()
        var disconnectedIDs: [String] = []
        tracker.registerDisconnectHandler { sessionID in
            disconnectedIDs.append(sessionID)
        }

        let snapshot = AgentSessionSnapshot(
            id: "session-guard-test",
            clientName: "claude",
            spaceID: UUID(),
            spaceName: "Work",
            activeTabID: tabID,
            activeURL: "https://example.com",
            lastActivityAt: Date()
        )
        tracker.updateSessions([snapshot])
        #expect(tracker.isTabActive(tabID) == true)
        #expect(tracker.cursorState(for: tabID) != nil)

        tracker.disconnectTab(tabID)
        #expect(disconnectedIDs == ["session-guard-test"])
        #expect(tracker.isTabActive(tabID) == false)
        #expect(tracker.cursorState(for: tabID) == nil)
        tracker.updateSessions([])
    }

    @Test @MainActor func activityTrackerReportsTabAndSpaceBusyState() {
        let tracker = AgentActivityTracker.shared
        let spaceID = UUID()
        let tabID = UUID()

        let snapshot = AgentSessionSnapshot(
            id: "session-busy-test",
            clientName: "codex",
            spaceID: spaceID,
            spaceName: "Research",
            activeTabID: tabID,
            activeURL: "https://example.com",
            lastActivityAt: Date()
        )
        tracker.updateSessions([snapshot])
        #expect(tracker.isSpaceActive(spaceID) == true)
        #expect(tracker.isSpaceBusy(spaceID) == false)
        #expect(tracker.isTabBusy(tabID) == false)

        tracker.updateCursor(for: tabID, status: "Clicking…", point: CGPoint(x: 50, y: 80), isBusy: true)
        #expect(tracker.isTabBusy(tabID) == true)
        #expect(tracker.isSpaceBusy(spaceID) == true)

        tracker.updateCursor(for: tabID, status: "Active", point: nil, isBusy: false)
        #expect(tracker.isTabBusy(tabID) == false)
        #expect(tracker.isSpaceBusy(spaceID) == false)

        tracker.updateSessions([])
    }

    @Test @MainActor func rainbowShimmerViewIsHitTestTransparentAndConfiguresCornerRadius() {
        let shimmer = TabAgentRainbowShimmerNSView(frame: NSRect(x: 0, y: 0, width: 220, height: 34))
        shimmer.configure(cornerRadius: 10, surfaceOpacity: 0.18, borderOpacity: 0.72)
        shimmer.layoutSubtreeIfNeeded()

        #expect(shimmer.hitTest(NSPoint(x: 40, y: 17)) == nil)
        #expect(shimmer.layer?.cornerRadius == 10)
        #expect(shimmer.layer?.masksToBounds == true)
    }

    @Test @MainActor func initialLiteModeDefaultsOffUnlessExplicitlyRequested() {
        #expect(AgentBrowserCoordinator.resolveInitialLiteMode(params: [:], focus: false) == false)
        #expect(AgentBrowserCoordinator.resolveInitialLiteMode(params: ["lite": true], focus: false) == true)
        #expect(AgentBrowserCoordinator.resolveInitialLiteMode(params: ["lite": true], focus: true) == false)
        #expect(AgentBrowserCoordinator.resolveInitialLiteMode(params: ["lite": true, "full": true], focus: false) == false)
    }

    @Test @MainActor func activityTrackerAutoDismissesVisualEffectsAfterIdleAndOnUserClick() async throws {
        let tracker = AgentActivityTracker.shared
        let tabID = UUID()
        let spaceID = UUID()

        tracker.beginOperation(for: tabID, status: "Clicking…", point: CGPoint(x: 120, y: 160))
        #expect(tracker.isTabActive(tabID) == true)
        #expect(tracker.isTabBusy(tabID) == true)

        // User click while operation is still in-flight must NOT dismiss active control
        tracker.dismissIdleVisualState(for: tabID)
        #expect(tracker.isTabActive(tabID) == true)

        // Once the operation ends, visual state lingers briefly and auto-clears after timeout
        tracker.endOperation(for: tabID, idleTimeout: 0.12)
        #expect(tracker.isTabActive(tabID) == true)

        try await Task.sleep(for: .milliseconds(240))
        #expect(tracker.isTabActive(tabID) == false)
        #expect(tracker.cursorState(for: tabID) == nil)

        // Fresh idle state can be dismissed immediately when the user clicks the page
        let snapshot = AgentSessionSnapshot(
            id: "session-dismiss-test",
            clientName: "cli",
            spaceID: spaceID,
            spaceName: "Default",
            activeTabID: tabID,
            activeURL: "https://example.com",
            lastActivityAt: Date()
        )
        tracker.updateSessions([snapshot])
        #expect(tracker.isTabActive(tabID) == true)
        #expect(tracker.isSpaceActive(spaceID) == true)

        tracker.dismissIdleVisualState(for: tabID)
        #expect(tracker.isTabActive(tabID) == false)
        #expect(tracker.cursorState(for: tabID) == nil)
        #expect(tracker.isSpaceActive(spaceID) == false)

        // Stale sessions older than visualControlIdleTimeout do not re-activate visual overlays
        let stale = AgentSessionSnapshot(
            id: "session-stale-test",
            clientName: "cli",
            spaceID: spaceID,
            spaceName: "Default",
            activeTabID: tabID,
            activeURL: "https://example.com",
            lastActivityAt: Date().addingTimeInterval(-(AgentActivityTracker.visualControlIdleTimeout + 5))
        )
        tracker.updateSessions([stale])
        #expect(tracker.isTabActive(tabID) == false)
        #expect(tracker.cursorState(for: tabID) == nil)
        #expect(tracker.isSpaceActive(spaceID) == false)

        tracker.updateSessions([])
    }
}
