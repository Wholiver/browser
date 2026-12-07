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

@MainActor
final class AgentActivityTracker: ObservableObject {
    static let shared = AgentActivityTracker()

    /// Eviction protection duration for tabs operated by an agent (2 minutes).
    static let protectionDuration: TimeInterval = 120
    /// Maximum concurrent live background Agent WebViews kept in RAM before LRU eviction.
    static let maxLiveAgentWebViews: Int = 3

    @Published private(set) var activeSessions: [AgentSessionSnapshot] = []
    @Published private(set) var activeSpaceIDs: Set<UUID> = []
    @Published private(set) var activeTabIDs: Set<UUID> = []

    private var protectedTabsUntil: [UUID: Date] = [:]
    private var tabLastTouchedAt: [UUID: Date] = [:]
    private var disconnectHandler: ((String) -> Void)?

    private init() {}

    func registerDisconnectHandler(_ handler: @escaping (String) -> Void) {
        disconnectHandler = handler
    }

    func disconnectSession(_ sessionID: String) {
        disconnectHandler?(sessionID)
    }

    func updateSessions(_ snapshots: [AgentSessionSnapshot]) {
        activeSessions = snapshots.sorted { $0.lastActivityAt > $1.lastActivityAt }
        activeSpaceIDs = Set(snapshots.compactMap(\.spaceID))
        activeTabIDs = Set(snapshots.compactMap(\.activeTabID))

        let now = Date()
        let protectionExpiry = now.addingTimeInterval(Self.protectionDuration)
        for tabID in activeTabIDs {
            protectedTabsUntil[tabID] = protectionExpiry
            if tabLastTouchedAt[tabID] == nil {
                tabLastTouchedAt[tabID] = now
            }
        }
        pruneExpiredProtections(now: now)
    }

    func markTabActive(_ tabID: UUID, now: Date = Date()) {
        protectedTabsUntil[tabID] = now.addingTimeInterval(Self.protectionDuration)
        tabLastTouchedAt[tabID] = now
        activeTabIDs.insert(tabID)
    }

    func handleTabWebViewDestroyed(tabID: UUID) {
        protectedTabsUntil.removeValue(forKey: tabID)
        tabLastTouchedAt.removeValue(forKey: tabID)
        activeTabIDs.remove(tabID)
    }

    func isSpaceActive(_ spaceID: UUID) -> Bool {
        activeSpaceIDs.contains(spaceID)
    }

    func isTabActive(_ tabID: UUID) -> Bool {
        activeTabIDs.contains(tabID)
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

    private func pruneExpiredProtections(now: Date = Date()) {
        let expired = protectedTabsUntil.filter { $0.value <= now }.map(\.key)
        for id in expired {
            protectedTabsUntil.removeValue(forKey: id)
            tabLastTouchedAt.removeValue(forKey: id)
        }
    }
}
