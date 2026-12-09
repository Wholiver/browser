import Foundation
import SwiftData

@MainActor
final class OnboardingManager: ObservableObject {
    static let shared = OnboardingManager()

    private let settings: SettingsStore

    init(settings: SettingsStore = .shared) {
        self.settings = settings
    }

    func shouldShowOnFirstLaunch(containerProvider: () throws -> ModelContainer = {
        try ModelConfiguration.createLinoContainer(isPrivate: false)
    }) -> Bool {
        if settings.hasCompletedOnboarding {
            return false
        }

        // If the flag was explicitly reset (e.g. for testing or revisit), respect it.
        if settings.hasStoredOnboardingFlag {
            return true
        }

        // Upgrade path: skip onboarding for existing users who already have browser data.
        if let container = try? containerProvider(),
           Self.hasExistingUserData(in: ModelContext(container))
        {
            settings.hasCompletedOnboarding = true
            return false
        }

        return true
    }

    func markCompleted() {
        settings.hasCompletedOnboarding = true
    }

    func reset() {
        settings.hasCompletedOnboarding = false
    }

    static func hasExistingUserData(in context: ModelContext) -> Bool {
        let tabCount = (try? context.fetchCount(FetchDescriptor<Tab>())) ?? 0
        if tabCount > 0 { return true }

        let historyCount = (try? context.fetchCount(FetchDescriptor<History>())) ?? 0
        if historyCount > 0 { return true }

        let downloadCount = (try? context.fetchCount(FetchDescriptor<Download>())) ?? 0
        if downloadCount > 0 { return true }

        let containers = (try? context.fetch(FetchDescriptor<TabContainer>())) ?? []
        if containers.count > 1 { return true }
        if let onlyContainer = containers.first, onlyContainer.name != "Default" {
            return true
        }

        return false
    }
}
