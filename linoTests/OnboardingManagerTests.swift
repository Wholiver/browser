import Foundation
@testable import Lino
import SwiftData
import Testing

@Suite(.serialized)
struct OnboardingManagerTests {
    @MainActor
    @Test func detectsExistingUserData() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let modelContainer = try ModelContainer(for: TabContainer.self, History.self, Download.self, configurations: config)
        let context = ModelContext(modelContainer)

        // Empty store -> fresh user
        #expect(OnboardingManager.hasExistingUserData(in: context) == false)

        // Only a bare "Default" container -> still fresh user
        let defaultSpace = TabContainer(name: "Default", emoji: "•")
        context.insert(defaultSpace)
        try context.save()
        #expect(OnboardingManager.hasExistingUserData(in: context) == false)

        // Adding a tab -> existing user
        let tab = Tab(
            url: URL(string: "https://example.com")!,
            title: "Example",
            container: defaultSpace,
            type: .normal,
            order: 0,
            isPrivate: false
        )
        context.insert(tab)
        defaultSpace.tabs.append(tab)
        try context.save()
        #expect(OnboardingManager.hasExistingUserData(in: context) == true)
    }

    @MainActor
    @Test func skipsOnboardingWhenExistingDataDetected() throws {
        let key = "settings.onboarding.completed"
        let previousValue = UserDefaults.standard.object(forKey: key)
        defer {
            if let previousValue {
                UserDefaults.standard.set(previousValue, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
            SettingsStore.shared.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: key)
        }

        UserDefaults.standard.removeObject(forKey: key)
        SettingsStore.shared.hasCompletedOnboarding = false
        UserDefaults.standard.removeObject(forKey: key)

        let emptyConfig = ModelConfiguration(isStoredInMemoryOnly: true)
        let emptyContainer = try ModelContainer(for: TabContainer.self, History.self, Download.self, configurations: emptyConfig)
        let manager = OnboardingManager()
        #expect(manager.shouldShowOnFirstLaunch { emptyContainer } == true)

        let populatedConfig = ModelConfiguration(isStoredInMemoryOnly: true)
        let populatedContainer = try ModelContainer(for: TabContainer.self, History.self, Download.self, configurations: populatedConfig)
        let ctx = ModelContext(populatedContainer)
        let space = TabContainer(name: "Work", emoji: "💼")
        ctx.insert(space)
        try ctx.save()

        #expect(manager.shouldShowOnFirstLaunch { populatedContainer } == false)
        #expect(SettingsStore.shared.hasCompletedOnboarding == true)
    }
}
