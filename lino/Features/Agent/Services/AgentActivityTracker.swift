import Foundation
import SwiftUI

struct AgentSessionSnapshot: Identifiable, Sendable {
    let id: String
    let clientName: String
    let spaceID: UUID?
    let spaceName: String?
    let activeTabID: UUID?
    let activeURL: String?
    let lastActivityAt: Date
}

struct AgentCursorState: Equatable, Sendable {
    var point: CGPoint?
    var status: String
    var isBusy: Bool
    var lastUpdatedAt: Date
}

@MainActor
final class AgentActivityTracker: ObservableObject {
    static let shared = AgentActivityTracker()

    /// Eviction protection duration for tabs operated by an agent (2 minutes).
    static let protectionDuration: TimeInterval = 120
    /// Maximum concurrent live background Agent WebViews kept in RAM before LRU eviction.
    static let maxLiveAgentWebViews: Int = 3
    /// Duration visual control indicators (edge glow, cursor, tab shimmer) linger after
    /// the last Agent command completes before fading out automatically.
    static let visualControlIdleTimeout: TimeInterval = 4.5
    /// Delay after an operation ends before the cursor label transitions from busy to idle.
    static let cursorBusyCooldown: TimeInterval = 1.2

    @Published private(set) var activeSessions: [AgentSessionSnapshot] = []
    @Published private(set) var activeSpaceIDs: Set<UUID> = []
    @Published private(set) var activeTabIDs: Set<UUID> = []
    @Published private(set) var cursorStates: [UUID: AgentCursorState] = [:]

    private var protectedTabsUntil: [UUID: Date] = [:]
    private var tabLastTouchedAt: [UUID: Date] = [:]
    private var inFlightOperationCounts: [UUID: Int] = [:]
    private var idleResetTasks: [UUID: Task<Void, Never>] = [:]
    private var visualDeactivationTasks: [UUID: Task<Void, Never>] = [:]
    private var disconnectHandler: ((String) -> Void)?

    var hasAnyActiveVisualTab: Bool {
        !activeTabIDs.isEmpty
    }

    private init() {}

    func registerDisconnectHandler(_ handler: @escaping (String) -> Void) {
        disconnectHandler = handler
    }

    func disconnectSession(_ sessionID: String) {
        disconnectHandler?(sessionID)
    }

    func disconnectTab(_ tabID: UUID) {
        let matchingSessionIDs = activeSessions
            .filter { $0.activeTabID == tabID }
            .map(\.id)
        for sessionID in matchingSessionIDs {
            disconnectSession(sessionID)
        }
        inFlightOperationCounts.removeValue(forKey: tabID)
        clearVisualState(for: tabID)
    }

    func beginOperation(
        for tabID: UUID,
        status: String? = nil,
        point: CGPoint? = nil,
        now: Date = Date()
    ) {
        inFlightOperationCounts[tabID, default: 0] += 1
        idleResetTasks[tabID]?.cancel()
        idleResetTasks.removeValue(forKey: tabID)
        visualDeactivationTasks[tabID]?.cancel()
        visualDeactivationTasks.removeValue(forKey: tabID)

        protectedTabsUntil[tabID] = now.addingTimeInterval(Self.protectionDuration)
        tabLastTouchedAt[tabID] = now
        activeTabIDs.insert(tabID)

        if let status {
            let previousPoint = cursorStates[tabID]?.point
            cursorStates[tabID] = AgentCursorState(
                point: point ?? previousPoint,
                status: status,
                isBusy: true,
                lastUpdatedAt: now
            )
        } else if cursorStates[tabID] == nil {
            cursorStates[tabID] = AgentCursorState(
                point: point,
                status: "Active",
                isBusy: false,
                lastUpdatedAt: now
            )
        }
    }

    func endOperation(
        for tabID: UUID,
        idleTimeout: TimeInterval = AgentActivityTracker.visualControlIdleTimeout
    ) {
        let remaining = max(0, (inFlightOperationCounts[tabID] ?? 0) - 1)
        if remaining > 0 {
            inFlightOperationCounts[tabID] = remaining
            return
        }
        inFlightOperationCounts.removeValue(forKey: tabID)

        guard activeTabIDs.contains(tabID) || cursorStates[tabID] != nil else { return }
        scheduleBusyCooldown(for: tabID, delay: Self.cursorBusyCooldown)
        scheduleVisualDeactivation(for: tabID, delay: idleTimeout)
    }

    /// Immediately clears lingering visual effects when the user clicks inside a tab
    /// that is no longer executing an in-flight Agent operation.
    func dismissIdleVisualState(for tabID: UUID) {
        guard inFlightOperationCounts[tabID, default: 0] == 0 else { return }
        guard activeTabIDs.contains(tabID) || cursorStates[tabID] != nil else { return }
        clearVisualState(for: tabID)
    }

    func updateSessions(
        _ snapshots: [AgentSessionSnapshot],
        now: Date = Date(),
        visualIdleTimeout: TimeInterval = AgentActivityTracker.visualControlIdleTimeout
    ) {
        activeSessions = snapshots.sorted { $0.lastActivityAt > $1.lastActivityAt }

        var nextActiveTabs: Set<UUID> = Set(inFlightOperationCounts.keys)
        var nextActiveSpaces: Set<UUID> = []
        let protectionExpiry = now.addingTimeInterval(Self.protectionDuration)

        for snapshot in snapshots {
            let tabID = snapshot.activeTabID
            let isInFlight = tabID.map { inFlightOperationCounts[$0, default: 0] > 0 } ?? false
            let elapsed = max(0, now.timeIntervalSince(snapshot.lastActivityAt))
            let isVisuallyRecent = elapsed < visualIdleTimeout

            if let tabID {
                protectedTabsUntil[tabID] = protectionExpiry
                if tabLastTouchedAt[tabID] == nil {
                    tabLastTouchedAt[tabID] = now
                }
                if isInFlight || isVisuallyRecent {
                    nextActiveTabs.insert(tabID)
                    if let spaceID = snapshot.spaceID {
                        nextActiveSpaces.insert(spaceID)
                    }
                    if cursorStates[tabID] == nil {
                        cursorStates[tabID] = AgentCursorState(
                            point: nil,
                            status: "Active",
                            isBusy: false,
                            lastUpdatedAt: now
                        )
                    }
                    if !isInFlight {
                        let remaining = max(0.05, visualIdleTimeout - elapsed)
                        scheduleVisualDeactivation(for: tabID, delay: remaining)
                    }
                }
            } else if isVisuallyRecent, let spaceID = snapshot.spaceID {
                nextActiveSpaces.insert(spaceID)
            }
        }

        activeTabIDs = nextActiveTabs
        activeSpaceIDs = nextActiveSpaces

        let inactiveCursorIDs = cursorStates.keys.filter { !activeTabIDs.contains($0) }
        for id in inactiveCursorIDs {
            cursorStates.removeValue(forKey: id)
            idleResetTasks[id]?.cancel()
            idleResetTasks.removeValue(forKey: id)
            visualDeactivationTasks[id]?.cancel()
            visualDeactivationTasks.removeValue(forKey: id)
        }
        pruneExpiredProtections(now: now)
    }

    func markTabActive(
        _ tabID: UUID,
        now: Date = Date(),
        visualIdleTimeout: TimeInterval = AgentActivityTracker.visualControlIdleTimeout
    ) {
        protectedTabsUntil[tabID] = now.addingTimeInterval(Self.protectionDuration)
        tabLastTouchedAt[tabID] = now
        activeTabIDs.insert(tabID)
        if cursorStates[tabID] == nil {
            cursorStates[tabID] = AgentCursorState(
                point: nil,
                status: "Active",
                isBusy: false,
                lastUpdatedAt: now
            )
        }
        if inFlightOperationCounts[tabID, default: 0] == 0 {
            scheduleVisualDeactivation(for: tabID, delay: visualIdleTimeout)
        }
    }

    func updateCursor(
        for tabID: UUID,
        status: String,
        point: CGPoint? = nil,
        isBusy: Bool = true
    ) {
        let now = Date()
        let previousPoint = cursorStates[tabID]?.point
        cursorStates[tabID] = AgentCursorState(
            point: point ?? previousPoint,
            status: status,
            isBusy: isBusy,
            lastUpdatedAt: now
        )

        idleResetTasks[tabID]?.cancel()
        idleResetTasks[tabID] = nil

        let isInFlight = inFlightOperationCounts[tabID, default: 0] > 0
        if isBusy && !isInFlight {
            scheduleBusyCooldown(for: tabID, delay: Self.cursorBusyCooldown, expectedUpdatedAt: now)
        }
        if !isInFlight && activeTabIDs.contains(tabID) {
            scheduleVisualDeactivation(for: tabID, delay: Self.visualControlIdleTimeout)
        }
    }

    func cursorState(for tabID: UUID) -> AgentCursorState? {
        cursorStates[tabID]
    }

    func handleTabWebViewDestroyed(tabID: UUID) {
        protectedTabsUntil.removeValue(forKey: tabID)
        tabLastTouchedAt.removeValue(forKey: tabID)
        inFlightOperationCounts.removeValue(forKey: tabID)
        clearVisualState(for: tabID)
    }

    func isSpaceActive(_ spaceID: UUID) -> Bool {
        activeSpaceIDs.contains(spaceID)
    }

    func isSpaceBusy(_ spaceID: UUID) -> Bool {
        activeSessions.contains { session in
            guard session.spaceID == spaceID, let tabID = session.activeTabID else { return false }
            return cursorStates[tabID]?.isBusy == true
        }
    }

    func isTabActive(_ tabID: UUID) -> Bool {
        activeTabIDs.contains(tabID)
    }

    func isTabBusy(_ tabID: UUID) -> Bool {
        cursorStates[tabID]?.isBusy == true
    }

    func lastTouchedDate(for tabID: UUID) -> Date {
        tabLastTouchedAt[tabID] ?? .distantPast
    }

    func isTabProtectedFromEviction(_ tabID: UUID, now: Date = Date()) -> Bool {
        guard let expiry = protectedTabsUntil[tabID] else { return false }
        if expiry > now {
            return true
        }
        protectedTabsUntil.removeValue(forKey: tabID)
        tabLastTouchedAt.removeValue(forKey: tabID)
        return false
    }

    func activeSessionCount(forSpace spaceID: UUID) -> Int {
        activeSessions.count { $0.spaceID == spaceID }
    }

    private func scheduleBusyCooldown(
        for tabID: UUID,
        delay: TimeInterval,
        expectedUpdatedAt: Date? = nil
    ) {
        idleResetTasks[tabID]?.cancel()
        idleResetTasks[tabID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.05, delay)))
            guard !Task.isCancelled, let self else { return }
            guard self.inFlightOperationCounts[tabID, default: 0] == 0 else { return }
            guard var current = self.cursorStates[tabID] else { return }
            if let expectedUpdatedAt, current.lastUpdatedAt != expectedUpdatedAt {
                return
            }
            if current.isBusy || current.status != "Active" {
                current.isBusy = false
                current.status = "Active"
                self.cursorStates[tabID] = current
            }
        }
    }

    private func scheduleVisualDeactivation(for tabID: UUID, delay: TimeInterval) {
        visualDeactivationTasks[tabID]?.cancel()
        visualDeactivationTasks[tabID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.05, delay)))
            guard !Task.isCancelled, let self else { return }
            guard self.inFlightOperationCounts[tabID, default: 0] == 0 else { return }
            self.clearVisualState(for: tabID)
        }
    }

    private func clearVisualState(for tabID: UUID) {
        activeTabIDs.remove(tabID)
        cursorStates.removeValue(forKey: tabID)
        idleResetTasks[tabID]?.cancel()
        idleResetTasks.removeValue(forKey: tabID)
        visualDeactivationTasks[tabID]?.cancel()
        visualDeactivationTasks.removeValue(forKey: tabID)
        activeSpaceIDs = Set(
            activeSessions.compactMap { session -> UUID? in
                guard let spaceID = session.spaceID,
                      let sessionTabID = session.activeTabID,
                      activeTabIDs.contains(sessionTabID)
                else {
                    return nil
                }
                return spaceID
            }
        )
    }

    private func pruneExpiredProtections(now: Date = Date()) {
        let expired = protectedTabsUntil.filter { $0.value <= now }.map(\.key)
        for id in expired {
            protectedTabsUntil.removeValue(forKey: id)
            tabLastTouchedAt.removeValue(forKey: id)
        }
    }
}
