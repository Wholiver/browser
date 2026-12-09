import AppKit
import Foundation

@MainActor
final class AgentBrowserHostRegistry {
    static let shared = AgentBrowserHostRegistry()

    private(set) weak var tabManager: TabManager?
    private(set) weak var historyManager: HistoryManager?
    private(set) weak var downloadManager: DownloadManager?
    private var waiters: [UUID: CheckedContinuation<TabManager, Error>] = [:]

    private init() {}

    func register(
        tabManager: TabManager,
        historyManager: HistoryManager,
        downloadManager: DownloadManager
    ) {
        self.tabManager = tabManager
        self.historyManager = historyManager
        self.downloadManager = downloadManager

        let pending = Array(waiters.values)
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(returning: tabManager)
        }
    }

    func requireTabManager(timeoutMs: Int = 5000) async throws -> TabManager {
        if let tabManager {
            return tabManager
        }
        let waiterID = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            waiters[waiterID] = continuation
            let delay = DispatchTimeInterval.milliseconds(max(100, timeoutMs))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let waiter = self.waiters.removeValue(forKey: waiterID) else {
                    return
                }
                if let tabManager = self.tabManager {
                    waiter.resume(returning: tabManager)
                } else {
                    waiter.resume(throwing: AgentError(
                        code: .hostUnavailable,
                        message: "Lino browser window is not ready yet."
                    ))
                }
            }
        }
    }
}

private final class AgentSessionState {
    let id: String
    var clientName: String
    var spaceID: UUID?
    var activeTabID: UUID?
    var snapshots: [UUID: AgentPageSnapshot] = [:]
    var lastActivityAt: Date = Date()

    init(id: String, clientName: String = "agent") {
        self.id = id
        self.clientName = clientName
    }
}

@MainActor
final class AgentBrowserCoordinator {
    static let shared = AgentBrowserCoordinator()

    private static let sessionIdleTTL: TimeInterval = 30 * 60
    private var sessions: [String: AgentSessionState] = [:]
    private var lastPruneAt: Date = .distantPast

    private init() {
        AgentActivityTracker.shared.registerDisconnectHandler { [weak self] sessionID in
            self?.disconnectSession(sessionID)
        }
    }

    func disconnectSession(_ sessionID: String) {
        sessions.removeValue(forKey: sessionID)
        syncActivityTracker()
    }

    func handleRPC(method: String, params: [String: Any]) async -> [String: Any] {
        // Lightweight health probe does not create an active session entry
        if method == "health" {
            return ["ok": true, "status": "ready", "version": "2.0"]
        }

        let sessionID = (params["session_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSessionID = (sessionID?.isEmpty == false) ? sessionID! : "default"
        let clientName = (params["client"] as? String) ?? "agent"
        let session = getOrCreateSession(id: resolvedSessionID, clientName: clientName)
        session.lastActivityAt = Date()

        do {
            let result = try await dispatch(method: method, params: params, session: session)
            session.lastActivityAt = Date()
            pruneStaleStateIfNeeded()
            syncActivityTracker()
            var response: [String: Any] = ["ok": true, "session_id": session.id]
            for (key, value) in result {
                response[key] = value
            }
            return response
        } catch let agentError as AgentError {
            session.lastActivityAt = Date()
            pruneStaleStateIfNeeded()
            syncActivityTracker()
            var payload = agentError.toPayload()
            payload["session_id"] = session.id
            return payload
        } catch {
            session.lastActivityAt = Date()
            pruneStaleStateIfNeeded()
            syncActivityTracker()
            return AgentError(code: .executionFailed, message: error.localizedDescription).toPayload()
        }
    }

    // MARK: - Space Resolution Helper (Testable)

    private static func cursorStatus(forBatchStepOp op: String?) -> String {
        switch op {
        case "click", "dblclick":
            return "Clicking…"
        case "hover":
            return "Hovering…"
        case "fill", "type":
            return "Typing…"
        case "select", "check":
            return "Selecting…"
        case "scroll":
            return "Scrolling…"
        case "press":
            return "Pressing key…"
        case "wait":
            return "Waiting…"
        default:
            return "Working…"
        }
    }

    static func resolveDefaultSpaceID(
        mode: AgentDefaultSpaceMode,
        availableIDs: [UUID],
        activeSpaceID: UUID?
    ) -> UUID? {
        switch mode {
        case .specific(let id):
            return availableIDs.contains(id) ? id : nil
        case .active:
            if let activeSpaceID, availableIDs.contains(activeSpaceID) {
                return activeSpaceID
            }
            return availableIDs.first
        case .ask:
            // Auto-connect seamlessly when there is only 1 Space
            return availableIDs.count == 1 ? availableIDs.first : nil
        }
    }

    // MARK: - Dispatch

    private func dispatch(
        method: String,
        params: [String: Any],
        session: AgentSessionState
    ) async throws -> [String: Any] {
        let tabManager = try await AgentBrowserHostRegistry.shared.requireTabManager()

        switch method {
        case "space.list":
            let spaces = listSpaces(tabManager: tabManager)
            return [
                "spaces": spaces.map { spaceDict($0) },
                "bound_space_id": session.spaceID?.uuidString ?? "",
                "default_space_mode": SettingsStore.shared.agentDefaultSpaceMode.rawStorageValue,
                "text": formatSpacesText(spaces, boundID: session.spaceID)
            ]

        case "space.bind":
            guard let query = (params["space"] as? String) ?? (params["space_id"] as? String) ?? (params["name"] as? String),
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                throw AgentError(code: .invalidParams, message: "Missing 'space' parameter.")
            }
            let container = try findContainer(matching: query, in: tabManager)
            session.spaceID = container.id
            if let currentTab = session.activeTabID.flatMap({ findTab(id: $0, in: container) }) {
                session.activeTabID = currentTab.id
            } else {
                session.activeTabID = container.tabs.sorted(by: { ($0.lastAccessedAt ?? .distantPast) > ($1.lastAccessedAt ?? .distantPast) }).first?.id
            }
            return [
                "space": spaceDict(summarize(container, activeID: tabManager.activeContainer?.id)),
                "text": "Bound to Space \(container.emoji) \(container.name)"
            ]

        case "space.create":
            let name = (params["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (name?.isEmpty == false) ? name! : "Agent Space"
            let emoji = (params["emoji"] as? String) ?? "🤖"
            let isEphemeral = (params["ephemeral"] as? Bool) ?? true
            let previousContainer = tabManager.activeContainer
            let previousTab = tabManager.activeTab
            let created = tabManager.createContainer(name: resolvedName, emoji: emoji, isEphemeral: isEphemeral)
            if let previousContainer {
                tabManager.activateContainer(previousContainer, activateLastAccessedTab: false)
                if let previousTab {
                    tabManager.activateTab(previousTab)
                }
            }
            session.spaceID = created.id
            session.activeTabID = nil
            return [
                "space": spaceDict(summarize(created, activeID: tabManager.activeContainer?.id)),
                "text": "Created and bound Space \(created.emoji) \(created.name) (ephemeral=\(isEphemeral))"
            ]

        case "tab.list":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tabs = container.tabs.sorted(by: { $0.order < $1.order }).map { summarizeTab($0, activeTabID: session.activeTabID) }
            let lines = tabs.map { t in
                let mark = t.isActive ? "*" : " "
                let lite = t.isLite ? " [lite]" : ""
                return "\(mark)\(t.shortID)\(lite) | \(t.title) | \(t.url)"
            }
            return [
                "space_id": container.id.uuidString,
                "tabs": tabs.map { tabDict($0) },
                "text": lines.isEmpty ? "(no tabs in space \(container.name))" : lines.joined(separator: "\n")
            ]

        case "tab.open":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let urlStr = (params["url"] as? String) ?? "about:blank"
            guard let url = normalizeURL(urlStr) else {
                throw AgentError(code: .invalidParams, message: "Invalid URL: \(urlStr)")
            }
            let focus = (params["focus"] as? Bool) ?? false
            let lite = Self.resolveInitialLiteMode(params: params, focus: focus)
            let tab = tabManager.openTabInContainer(
                container,
                url: url,
                historyManager: AgentBrowserHostRegistry.shared.historyManager,
                downloadManager: AgentBrowserHostRegistry.shared.downloadManager,
                focusAfterOpening: focus,
                loadSilently: true,
                isAgentControlled: true,
                initialLiteMode: lite
            )
            session.activeTabID = tab.id
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Navigating…")
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            tabManager.enforceLiveWebViewBudget()

            if let page = tab.browserPage {
                page.ensureAgentRuntimeInstalled()
                if !focus {
                    page.ensureOffscreenViewportIfNeeded()
                }
                if urlStr != "about:blank" {
                    let timeoutMs = (params["timeout_ms"] as? Int) ?? 12_000
                    let until = (params["until"] as? String) ?? "ready"
                    try await waitForPageReadiness(page: page, until: until, timeoutMs: timeoutMs)
                }
            }

            let observeMode = (params["observe"] as? String) ?? "snap"
            return try await buildObserveAfterNav(tab: tab, session: session, mode: observeMode, params: params)

        case "tab.close":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            session.snapshots.removeValue(forKey: tab.id)
            if session.activeTabID == tab.id {
                session.activeTabID = nil
            }
            AgentActivityTracker.shared.handleTabWebViewDestroyed(tabID: tab.id)
            tabManager.closeTab(tab: tab)
            return ["text": "Closed tab \(shortID(for: tab.id))"]

        case "tab.switch":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            session.activeTabID = tab.id
            AgentActivityTracker.shared.markTabActive(tab.id)
            return ["text": "Switched agent tab to \(shortID(for: tab.id)) (\(tab.url.absoluteString))"]

        case "tab.focus":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            let wasLite = tab.isAgentLiteMode
            tabManager.activateContainer(container, activateLastAccessedTab: false)
            tabManager.activateTab(tab)
            // If tab was already active in UI, ensure lite mode still upgrades to full
            if wasLite && tab.isAgentLiteMode {
                await upgradeTabToFullModeIfNeeded(tab: tab, waitForReload: false)
            }
            session.activeTabID = tab.id
            return ["text": "Focused tab \(shortID(for: tab.id)) in Lino window"]

        case "tab.lite":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            let enabled = (params["enabled"] as? Bool) ?? true
            tab.isAgentLiteMode = enabled
            if let page = ensurePageReady(for: tab, tabManager: tabManager) {
                await page.setLiteResourceBlocking(enabled)
            }
            return ["text": "Tab \(shortID(for: tab.id)) lite mode = \(enabled)"]

        case "nav.goto":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let urlStr = (params["url"] as? String) ?? ""
            guard let url = normalizeURL(urlStr) else {
                throw AgentError(code: .invalidParams, message: "Invalid URL: \(urlStr)")
            }
            let tab: Tab
            let createdFreshTab: Bool
            if let existing = try? resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager) {
                tab = existing
                createdFreshTab = false
            } else {
                let lite = Self.resolveInitialLiteMode(params: params, focus: false)
                tab = tabManager.openTabInContainer(
                    container,
                    url: url,
                    historyManager: AgentBrowserHostRegistry.shared.historyManager,
                    downloadManager: AgentBrowserHostRegistry.shared.downloadManager,
                    focusAfterOpening: false,
                    loadSilently: true,
                    isAgentControlled: true,
                    initialLiteMode: lite
                )
                createdFreshTab = true
            }
            tab.isAgentControlled = true
            session.activeTabID = tab.id
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Navigating…")
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            tabManager.enforceLiveWebViewBudget()

            guard let page = ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Failed to initialize page.")
            }
            page.ensureAgentRuntimeInstalled()
            page.ensureOffscreenViewportIfNeeded()

            if !createdFreshTab {
                if (params["full"] as? Bool) == true, tab.isAgentLiteMode {
                    tab.isAgentLiteMode = false
                    await page.setLiteResourceBlocking(false)
                }
                page.load(URLRequest(url: url))
            }

            let timeoutMs = (params["timeout_ms"] as? Int) ?? 12_000
            let until = (params["until"] as? String) ?? "ready"
            try await waitForPageReadiness(page: page, until: until, timeoutMs: timeoutMs)

            let observeMode = (params["observe"] as? String) ?? "snap"
            return try await buildObserveAfterNav(tab: tab, session: session, mode: observeMode, params: params)

        case "nav.back", "nav.forward", "nav.reload":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Navigating…")
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            guard let page = ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            page.ensureAgentRuntimeInstalled()
            page.ensureOffscreenViewportIfNeeded()
            if method == "nav.back" { page.goBack() }
            else if method == "nav.forward" { page.goForward() }
            else { page.reload() }
            let timeoutMs = (params["timeout_ms"] as? Int) ?? 10_000
            let until = (params["until"] as? String) ?? "ready"
            try await waitForPageReadiness(page: page, until: until, timeoutMs: timeoutMs)
            let observeMode = (params["observe"] as? String) ?? "snap"
            return try await buildObserveAfterNav(tab: tab, session: session, mode: observeMode, params: params)

        case "nav.wait":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Waiting…")
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            guard let page = ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            page.ensureAgentRuntimeInstalled()
            page.ensureOffscreenViewportIfNeeded()
            let until = (params["until"] as? String) ?? "ready"
            let timeoutMs = (params["timeout_ms"] as? Int) ?? 10_000
            if until == "ready" || until == "load" {
                _ = try? await page.waitForNavigationReady(until: until == "load" ? .load : .interactive, timeoutMs: timeoutMs)
            } else {
                var step: [String: Any] = ["op": "wait", "until": until, "timeout_ms": timeoutMs]
                if until == "selector" {
                    guard let sel = params["selector"] as? String, !sel.isEmpty else {
                        throw AgentError(code: .invalidParams, message: "Missing 'selector' for wait(selector).")
                    }
                    step["selector"] = sel
                } else if until == "text" {
                    guard let txt = params["text"] as? String, !txt.isEmpty else {
                        throw AgentError(code: .invalidParams, message: "Missing 'text' for wait(text).")
                    }
                    step["text"] = txt
                } else {
                    if let sel = params["selector"] as? String { step["selector"] = sel }
                    if let txt = params["text"] as? String { step["text"] = txt }
                }
                let res = try await callWithRuntime(
                    on: page,
                    body: "return await window.__linoAgent.execBatch([step]);",
                    arguments: ["step": step]
                ) as? [String: Any]
                if (res?["ok"] as? Bool) != true {
                    let err = (res?["error"] as? String) ?? "WAIT_TIMEOUT"
                    throw AgentError(code: .timeout, message: "wait(\(until)) timed out: \(err)")
                }
            }
            return ["text": "wait(\(until)) completed | url=\(page.currentURL?.absoluteString ?? tab.url.absoluteString)"]

        case "observe.snap":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Inspecting…")
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            let snapshot = try await captureSnapshot(tab: tab, tabManager: tabManager, params: params)
            session.snapshots[tab.id] = snapshot
            let text = AgentSnapshotDiffer.formatFull(snapshot, maxChars: params["max_chars"] as? Int)
            return ["text": text, "url": snapshot.url, "tab_id": tab.id.uuidString]

        case "observe.diff":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Inspecting…")
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            let previous = session.snapshots[tab.id]
            let current = try await captureSnapshot(tab: tab, tabManager: tabManager, params: params)
            session.snapshots[tab.id] = current
            let text = AgentSnapshotDiffer.formatDiff(previous: previous, current: current, maxChars: params["max_chars"] as? Int)
            return ["text": text, "url": current.url, "tab_id": tab.id.uuidString]

        case "observe.read":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Reading…")
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            return try await performRead(tab: tab, tabManager: tabManager, params: params)

        case "observe.shot":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Capturing…")
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            guard let page = ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            page.ensureOffscreenViewportIfNeeded()
            // Auto-upgrade smart lite tab to full page resources before taking a visual screenshot
            if tab.isAgentLiteMode {
                await upgradeTabToFullModeIfNeeded(tab: tab, waitForReload: true)
            }
            let maxWidth = (params["max_width"] as? Int) ?? 1024
            let data = try await captureCompressedJPEG(page: page, maxWidth: CGFloat(maxWidth))
            if let outPath = params["out"] as? String, !outPath.isEmpty {
                let outURL = URL(fileURLWithPath: outPath)
                try data.write(to: outURL)
                return ["path": outURL.path, "bytes": data.count, "text": "Saved screenshot (\(data.count) bytes) to \(outURL.path)"]
            }
            let base64 = data.base64EncodedString()
            return [
                "mime": "image/jpeg",
                "base64": base64,
                "bytes": data.count,
                "text": "Captured JPEG screenshot (\(data.count) bytes, maxWidth=\(maxWidth))"
            ]

        case "observe.logs":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            guard let page = ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            if let enable = params["enable"] as? Bool {
                if enable {
                    try await installPageLogger(on: page)
                    return ["text": "Page console/network logging enabled for tab \(shortID(for: tab.id))."]
                } else {
                    _ = try? await page.callPageJavaScript("window.__linoAgentLogEnabled = false; return true;")
                    return ["text": "Page console/network logging disabled for tab \(shortID(for: tab.id))."]
                }
            }
            try await installPageLogger(on: page)
            let clear = (params["clear"] as? Bool) ?? true
            let logs = (try? await page.callPageJavaScript(
                "const arr = (window.__linoAgentLogs || []).slice(); if (clear) window.__linoAgentLogs = []; return arr;",
                arguments: ["clear": clear]
            ) as? [String]) ?? []
            return [
                "logs": logs,
                "text": logs.isEmpty ? "(no captured console/network errors)" : logs.joined(separator: "\n")
            ]

        case "act.batch":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            guard let steps = params["steps"] as? [[String: Any]], !steps.isEmpty else {
                throw AgentError(code: .invalidParams, message: "Missing non-empty 'steps' array.")
            }
            guard let page = ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            tab.isAgentControlled = true
            AgentActivityTracker.shared.beginOperation(
                for: tab.id,
                status: Self.cursorStatus(forBatchStepOp: steps.first?["op"] as? String)
            )
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            page.ensureAgentRuntimeInstalled()
            page.ensureOffscreenViewportIfNeeded()

            let returnMode = (params["return"] as? String) ?? "diff"
            var snapOpts = buildSnapOptions(from: params)
            snapOpts["returnMode"] = returnMode

            // Single fused IPC round-trip: execute steps + settle + capture snapshot
            let fused = try await callWithRuntime(
                on: page,
                body: "return await window.__linoAgent.execAndSnap(steps, snapOpts);",
                arguments: ["steps": steps, "snapOpts": snapOpts]
            ) as? [String: Any] ?? [:]

            let batchRes = fused["batch"] as? [String: Any] ?? [:]
            let rawSnap = fused["snap"] as? [String: Any]

            if let pointer = batchRes["lastPointer"] as? [String: Any],
               let px = (pointer["x"] as? NSNumber)?.doubleValue,
               let py = (pointer["y"] as? NSNumber)?.doubleValue
            {
                let op = (pointer["op"] as? String) ?? (steps.last?["op"] as? String)
                AgentActivityTracker.shared.updateCursor(
                    for: tab.id,
                    status: Self.cursorStatus(forBatchStepOp: op),
                    point: CGPoint(x: px, y: py),
                    isBusy: true
                )
            }

            let batchOK = (batchRes["ok"] as? Bool) ?? false
            let executed = (batchRes["executed"] as? Int) ?? 0
            let elapsedMs = (batchRes["elapsedMs"] as? Int) ?? 0

            if !batchOK {
                let errMsg = (batchRes["error"] as? String) ?? "Batch failed"
                let failedStep = (batchRes["failedStep"] as? Int) ?? executed
                if errMsg.hasPrefix("REF_STALE:") {
                    let refreshed: AgentPageSnapshot
                    if let rawSnap, let parsed = AgentPageSnapshot(tabShortID: shortID(for: tab.id), dictionary: rawSnap) {
                        refreshed = parsed
                    } else {
                        refreshed = try await captureSnapshot(tab: tab, tabManager: tabManager, params: params)
                    }
                    session.snapshots[tab.id] = refreshed
                    let snapText = AgentSnapshotDiffer.formatFull(refreshed, maxChars: params["max_chars"] as? Int)
                    return [
                        "ok": false,
                        "code": AgentErrorCode.refStale.rawValue,
                        "message": "Step \(failedStep) failed (\(errMsg)). Refreshed snapshot attached.",
                        "text": "err step \(failedStep): \(errMsg)\n\(snapText)"
                    ]
                }
                throw AgentError(code: .executionFailed, message: "Step \(failedStep) failed: \(errMsg)")
            }

            let prefix = "ok \(elapsedMs)ms (\(executed) step\(executed == 1 ? "" : "s"))"
            if returnMode == "none" {
                return ["text": prefix]
            }

            let current: AgentPageSnapshot
            if let rawSnap, let parsed = AgentPageSnapshot(tabShortID: shortID(for: tab.id), dictionary: rawSnap) {
                current = parsed
            } else {
                current = try await captureSnapshot(tab: tab, tabManager: tabManager, params: params)
            }
            let previous = session.snapshots[tab.id]
            session.snapshots[tab.id] = current

            let text = returnMode == "snap"
                ? "\(prefix)\n\(AgentSnapshotDiffer.formatFull(current, maxChars: params["max_chars"] as? Int))"
                : AgentSnapshotDiffer.formatDiff(previous: previous, current: current, headerPrefix: prefix, maxChars: params["max_chars"] as? Int)

            return ["text": text, "url": current.url, "elapsed_ms": elapsedMs]

        case "eval":
            let container = try resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try resolveTab(for: session, container: container, explicitTabID: params["tab_id"] as? String, tabManager: tabManager)
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Running script…")
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            guard let expression = params["expression"] as? String, !expression.isEmpty else {
                throw AgentError(code: .invalidParams, message: "Missing 'expression'.")
            }
            guard let page = ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            page.ensureOffscreenViewportIfNeeded()
            let wrapped = "return await (async () => { return (\(expression)); })();"
            let raw = try await page.callPageJavaScript(wrapped)
            let maxChars = (params["max_chars"] as? Int) ?? 4000
            let formatted = formatEvalResult(raw, maxChars: maxChars)
            return ["text": formatted]

        case "session.disconnect":
            sessions.removeValue(forKey: session.id)
            return ["text": "Disconnected session \(session.id)"]

        default:
            throw AgentError(code: .invalidParams, message: "Unknown method: \(method)")
        }
    }

    // MARK: - Helpers

    static func resolveInitialLiteMode(params: [String: Any], focus: Bool) -> Bool {
        if focus { return false }
        if (params["full"] as? Bool) == true { return false }
        if let explicitLite = params["lite"] as? Bool { return explicitLite }
        return false
    }

    private func upgradeTabToFullModeIfNeeded(tab: Tab, waitForReload: Bool) async {
        guard tab.isAgentLiteMode else { return }
        tab.isAgentLiteMode = false
        guard let page = tab.browserPage else { return }
        await page.setLiteResourceBlocking(false)
        page.reload()
        if waitForReload {
            _ = try? await page.waitForNavigationFinish(timeoutMs: 10_000)
        }
    }

    private func waitForPageReadiness(page: BrowserPage, until: String, timeoutMs: Int) async throws {
        switch until {
        case "load":
            _ = try? await page.waitForNavigationReady(until: .load, timeoutMs: timeoutMs)
        case "idle":
            _ = try? await page.waitForNavigationReady(until: .interactive, timeoutMs: timeoutMs)
            _ = try? await callWithRuntime(
                on: page,
                body: "return await window.__linoAgent.execBatch([{op:'wait',until:'idle',timeout_ms:ms}]);",
                arguments: ["ms": min(timeoutMs, 2500)]
            )
        default:
            _ = try? await page.waitForNavigationReady(until: .interactive, timeoutMs: timeoutMs)
        }
    }

    private func getOrCreateSession(id: String, clientName: String) -> AgentSessionState {
        if let existing = sessions[id] {
            if clientName != "agent" {
                existing.clientName = clientName
            }
            return existing
        }
        let created = AgentSessionState(id: id, clientName: clientName)
        sessions[id] = created
        return created
    }

    private func pruneStaleStateIfNeeded() {
        let now = Date()
        guard now.timeIntervalSince(lastPruneAt) >= 60 else { return }
        lastPruneAt = now

        // Remove idle sessions older than 30 minutes
        let expiredSessions = sessions.filter { now.timeIntervalSince($0.value.lastActivityAt) > Self.sessionIdleTTL }.map(\.key)
        for key in expiredSessions {
            sessions.removeValue(forKey: key)
        }

        // Remove cached snapshots for tabs that no longer exist
        if let tabManager = AgentBrowserHostRegistry.shared.tabManager {
            let liveTabIDs = Set(tabManager.fetchContainers().flatMap { $0.tabs.map(\.id) })
            for session in sessions.values {
                session.snapshots = session.snapshots.filter { liveTabIDs.contains($0.key) }
            }
        }
    }

    private func syncActivityTracker() {
        let tabManager = AgentBrowserHostRegistry.shared.tabManager
        let containers = tabManager?.fetchContainers() ?? []
        let snapshots = sessions.values.map { session in
            let container = session.spaceID.flatMap { id in containers.first(where: { $0.id == id }) }
            let tab = session.activeTabID.flatMap { tid in container?.tabs.first(where: { $0.id == tid }) }
            return AgentSessionSnapshot(
                id: session.id,
                clientName: session.clientName,
                spaceID: session.spaceID,
                spaceName: container.map { "\($0.emoji) \($0.name)" },
                activeTabID: session.activeTabID,
                activeURL: tab?.url.absoluteString,
                lastActivityAt: session.lastActivityAt
            )
        }
        AgentActivityTracker.shared.updateSessions(snapshots)
    }

    private func listSpaces(tabManager: TabManager) -> [AgentSpaceSummary] {
        let activeID = tabManager.activeContainer?.id
        return tabManager.fetchContainers().map { summarize($0, activeID: activeID) }
    }

    private func summarize(_ container: TabContainer, activeID: UUID?) -> AgentSpaceSummary {
        AgentSpaceSummary(
            id: container.id.uuidString,
            name: container.name,
            emoji: container.emoji,
            tabCount: container.tabs.count,
            isActive: container.id == activeID,
            isEphemeral: container.isEphemeral
        )
    }

    private func summarizeTab(_ tab: Tab, activeTabID: UUID?) -> AgentTabSummary {
        AgentTabSummary(
            id: tab.id.uuidString,
            shortID: shortID(for: tab.id),
            title: tab.title,
            url: tab.url.absoluteString,
            spaceID: tab.container.id.uuidString,
            isActive: tab.id == activeTabID,
            isLoading: tab.isLoading,
            isLite: tab.isAgentLiteMode,
            isAgentControlled: tab.isAgentControlled
        )
    }

    private func resolveSpace(
        for session: AgentSessionState,
        explicitSpace: String?,
        tabManager: TabManager
    ) throws -> TabContainer {
        if let explicitSpace, !explicitSpace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let container = try findContainer(matching: explicitSpace, in: tabManager)
            session.spaceID = container.id
            return container
        }

        let containers = tabManager.fetchContainers()
        if let boundID = session.spaceID,
           let container = containers.first(where: { $0.id == boundID })
        {
            return container
        }

        if let resolvedID = Self.resolveDefaultSpaceID(
            mode: SettingsStore.shared.agentDefaultSpaceMode,
            availableIDs: containers.map(\.id),
            activeSpaceID: tabManager.activeContainer?.id
        ),
           let container = containers.first(where: { $0.id == resolvedID })
        {
            session.spaceID = container.id
            return container
        }

        throw AgentError(
            code: .spaceRequired,
            message: "No Space bound for this session. Ask the user which Lino Space to use, then call space.bind (or space.create).",
            spaces: listSpaces(tabManager: tabManager)
        )
    }

    private func findContainer(matching query: String, in tabManager: TabManager) throws -> TabContainer {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let containers = tabManager.fetchContainers()
        if let uuid = UUID(uuidString: trimmed),
           let match = containers.first(where: { $0.id == uuid })
        {
            return match
        }
        if let exact = containers.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact
        }
        if let prefix = containers.first(where: { $0.name.lowercased().hasPrefix(trimmed.lowercased()) }) {
            return prefix
        }
        throw AgentError(
            code: .spaceNotFound,
            message: "Space '\(trimmed)' not found.",
            spaces: listSpaces(tabManager: tabManager)
        )
    }

    private func resolveTab(
        for session: AgentSessionState,
        container: TabContainer,
        explicitTabID: String?,
        tabManager: TabManager
    ) throws -> Tab {
        if let explicitTabID, !explicitTabID.isEmpty {
            let needle = explicitTabID.lowercased()
            if let uuid = UUID(uuidString: explicitTabID),
               let exact = container.tabs.first(where: { $0.id == uuid })
            {
                session.activeTabID = exact.id
                return exact
            }
            if let short = container.tabs.first(where: { shortID(for: $0.id).lowercased() == needle || $0.id.uuidString.lowercased().hasPrefix(needle) }) {
                session.activeTabID = short.id
                return short
            }
            throw AgentError(code: .tabNotFound, message: "Tab '\(explicitTabID)' not found in Space '\(container.name)'.")
        }

        if let activeID = session.activeTabID,
           let active = container.tabs.first(where: { $0.id == activeID })
        {
            return active
        }

        if let latest = container.tabs.sorted(by: { ($0.lastAccessedAt ?? .distantPast) > ($1.lastAccessedAt ?? .distantPast) }).first {
            session.activeTabID = latest.id
            return latest
        }

        throw AgentError(code: .tabNotFound, message: "No tabs open in Space '\(container.name)'. Call tab.open or nav.goto first.")
    }

    private func findTab(id: UUID, in container: TabContainer) -> Tab? {
        container.tabs.first(where: { $0.id == id })
    }

    private func ensurePageReady(for tab: Tab, tabManager: TabManager) -> BrowserPage? {
        if let page = tab.browserPage {
            return page
        }
        tab.restoreTransientState(
            historyManager: tab.historyManager ?? AgentBrowserHostRegistry.shared.historyManager ?? HistoryManager(
                modelContainer: tabManager.modelContainer,
                modelContext: tabManager.modelContext
            ),
            downloadManager: tab.downloadManager ?? AgentBrowserHostRegistry.shared.downloadManager ?? DownloadManager(
                modelContainer: tabManager.modelContainer,
                modelContext: tabManager.modelContext
            ),
            tabManager: tabManager,
            isPrivate: tab.isPrivate,
            initialLiteMode: tab.isAgentLiteMode
        )
        tab.browserPage?.ensureAgentRuntimeInstalled()
        tab.browserPage?.ensureOffscreenViewportIfNeeded()
        return tab.browserPage
    }

    /// Executes `body` assuming `window.__linoAgent` v2 is already pre-injected via `WKUserScript`
    /// (zero extra IPC round-trip). Only injects on-the-fly if running against an already-loaded legacy tab.
    private func callWithRuntime(
        on page: BrowserPage,
        body: String,
        arguments: [String: Any] = [:]
    ) async throws -> Any? {
        page.ensureAgentRuntimeInstalled()
        let guarded = """
        if (!(window.__linoAgent && window.__linoAgent.version === 2)) {
            return { __linoNeedsInject: true };
        }
        \(body)
        """
        let first = try await page.callAgentJavaScript(guarded, arguments: arguments)
        if let dict = first as? [String: Any], (dict["__linoNeedsInject"] as? Bool) == true {
            guard let source = AgentRuntimeScriptStore.runtimeSource() else {
                throw AgentError(code: .executionFailed, message: "agent-runtime.js missing from bundle.")
            }
            _ = try await page.callAgentJavaScript(source)
            return try await page.callAgentJavaScript(body, arguments: arguments)
        }
        return first
    }

    private func buildSnapOptions(from params: [String: Any]) -> [String: Any] {
        var opts: [String: Any] = [
            "viewport": (params["viewport"] as? Bool) ?? true,
            "mode": (params["mode"] as? String) ?? "interactive",
            "maxNodes": (params["max_nodes"] as? Int) ?? 80
        ]
        if let scope = params["scope"] as? String {
            opts["scope"] = scope
        }
        return opts
    }

    private func captureSnapshot(
        tab: Tab,
        tabManager: TabManager,
        params: [String: Any]
    ) async throws -> AgentPageSnapshot {
        guard let page = ensurePageReady(for: tab, tabManager: tabManager) else {
            throw AgentError(code: .executionFailed, message: "Page unavailable.")
        }
        tab.isAgentControlled = true
        AgentActivityTracker.shared.markTabActive(tab.id)
        page.ensureOffscreenViewportIfNeeded()

        let opts = buildSnapOptions(from: params)
        let raw = try await callWithRuntime(
            on: page,
            body: "return window.__linoAgent.snap(opts);",
            arguments: ["opts": opts]
        ) as? [String: Any] ?? [:]

        guard let snapshot = AgentPageSnapshot(tabShortID: shortID(for: tab.id), dictionary: raw) else {
            throw AgentError(code: .executionFailed, message: "Failed to parse page snapshot.")
        }
        return snapshot
    }

    private func performRead(
        tab: Tab,
        tabManager: TabManager,
        params: [String: Any]
    ) async throws -> [String: Any] {
        guard let page = ensurePageReady(for: tab, tabManager: tabManager) else {
            throw AgentError(code: .executionFailed, message: "Page unavailable.")
        }
        tab.isAgentControlled = true
        AgentActivityTracker.shared.markTabActive(tab.id)
        page.ensureOffscreenViewportIfNeeded()

        let readOpts: [String: Any] = [
            "maxChars": (params["max_chars"] as? Int) ?? 4000,
            "offset": (params["offset"] as? Int) ?? 0,
            "includeLinks": (params["links"] as? Bool) ?? false
        ]
        let raw = try await callWithRuntime(
            on: page,
            body: "return window.__linoAgent.read(opts);",
            arguments: ["opts": readOpts]
        ) as? [String: Any]
        let title = raw?["title"] as? String ?? tab.title
        let url = raw?["url"] as? String ?? tab.url.absoluteString
        let body = raw?["text"] as? String ?? ""
        let header = "@tab \(shortID(for: tab.id)) | \(title) | \(url)\n"
        return [
            "text": header + body,
            "url": url,
            "tab_id": tab.id.uuidString,
            "short_id": shortID(for: tab.id),
            "total_chars": raw?["totalChars"] as? Int ?? body.count,
            "truncated": raw?["truncated"] as? Bool ?? false
        ]
    }

    private func buildObserveAfterNav(
        tab: Tab,
        session: AgentSessionState,
        mode: String,
        params: [String: Any]
    ) async throws -> [String: Any] {
        let sid = shortID(for: tab.id)
        switch mode {
        case "snap":
            guard let tabManager = AgentBrowserHostRegistry.shared.tabManager else {
                throw AgentError(
                    code: .hostUnavailable,
                    message: "Lino browser window is not ready yet."
                )
            }
            let snap = try await captureSnapshot(tab: tab, tabManager: tabManager, params: params)
            session.snapshots[tab.id] = snap
            return [
                "tab_id": tab.id.uuidString,
                "short_id": sid,
                "url": snap.url,
                "text": AgentSnapshotDiffer.formatFull(snap, maxChars: params["max_chars"] as? Int)
            ]
        case "read":
            guard let tabManager = AgentBrowserHostRegistry.shared.tabManager else {
                throw AgentError(
                    code: .hostUnavailable,
                    message: "Lino browser window is not ready yet."
                )
            }
            return try await performRead(tab: tab, tabManager: tabManager, params: params)
        default:
            return [
                "tab_id": tab.id.uuidString,
                "short_id": sid,
                "url": tab.url.absoluteString,
                "text": "@tab \(sid) | \(tab.title) | \(tab.url.absoluteString)"
            ]
        }
    }

    private func captureCompressedJPEG(page: BrowserPage, maxWidth: CGFloat) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let config = BrowserSnapshotConfiguration(
                rect: nil,
                afterScreenUpdates: false,
                snapshotWidth: NSNumber(value: Double(maxWidth))
            )
            page.takeSnapshot(configuration: config) { image, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let image,
                      let tiff = image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff),
                      let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.65])
                else {
                    continuation.resume(throwing: AgentError(code: .executionFailed, message: "Screenshot encoding failed."))
                    return
                }
                continuation.resume(returning: jpeg)
            }
        }
    }

    private func installPageLogger(on page: BrowserPage) async throws {
        let script = """
        window.__linoAgentLogEnabled = true;
        if (window.__linoAgentLoggerInstalled) return true;
        window.__linoAgentLoggerInstalled = true;
        window.__linoAgentLogs = [];
        function pushLog(kind, msg) {
            if (!window.__linoAgentLogEnabled) return;
            window.__linoAgentLogs.push(kind + ': ' + String(msg).slice(0, 240));
            if (window.__linoAgentLogs.length > 50) window.__linoAgentLogs.shift();
        }
        const origErr = console.error;
        console.error = function(...args) { pushLog('console.error', args.join(' ')); return origErr.apply(this, args); };
        const origWarn = console.warn;
        console.warn = function(...args) { pushLog('console.warn', args.join(' ')); return origWarn.apply(this, args); };
        window.addEventListener('error', e => pushLog('error', e.message || e.type));
        window.addEventListener('unhandledrejection', e => pushLog('rejection', e.reason));
        const origFetch = window.fetch;
        if (origFetch) {
            window.fetch = async function(...args) {
                try {
                    const res = await origFetch.apply(this, args);
                    if (res.status >= 400) pushLog('fetch ' + res.status, String(args[0]));
                    return res;
                } catch (err) {
                    pushLog('fetch_err', String(args[0]) + ' ' + err);
                    throw err;
                }
            };
        }
        return true;
        """
        _ = try await page.callPageJavaScript(script)
    }

    private func normalizeURL(_ input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "about:blank" {
            return URL(string: "about:blank")
        }
        if let direct = URL(string: trimmed), direct.scheme != nil {
            return direct
        }
        return URL(string: "https://\(trimmed)")
    }

    private func shortID(for uuid: UUID) -> String {
        "t_" + String(uuid.uuidString.prefix(4)).lowercased()
    }

    private func spaceDict(_ s: AgentSpaceSummary) -> [String: Any] {
        [
            "id": s.id,
            "name": s.name,
            "emoji": s.emoji,
            "tabs": s.tabCount,
            "active": s.isActive,
            "ephemeral": s.isEphemeral
        ]
    }

    private func tabDict(_ t: AgentTabSummary) -> [String: Any] {
        [
            "id": t.id,
            "short_id": t.shortID,
            "title": t.title,
            "url": t.url,
            "space_id": t.spaceID,
            "active": t.isActive,
            "loading": t.isLoading,
            "lite": t.isLite,
            "agent": t.isAgentControlled
        ]
    }

    private func formatSpacesText(_ spaces: [AgentSpaceSummary], boundID: UUID?) -> String {
        spaces.map { s in
            let bound = (s.id == boundID?.uuidString) ? " [bound]" : ""
            let eph = s.isEphemeral ? " [ephemeral]" : ""
            return "\(s.emoji) \(s.name) (id=\(s.id), tabs=\(s.tabCount))\(bound)\(eph)"
        }.joined(separator: "\n")
    }

    private func formatEvalResult(_ raw: Any?, maxChars: Int) -> String {
        guard let raw else { return "null" }
        let text: String
        if let str = raw as? String {
            text = str
        } else if JSONSerialization.isValidJSONObject(raw),
                  let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
                  let json = String(data: data, encoding: .utf8)
        {
            text = json
        } else {
            text = String(describing: raw)
        }
        if text.count > maxChars, maxChars > 32 {
            return String(text.prefix(maxChars - 16)) + "\n...[truncated]"
        }
        return text
    }
}
