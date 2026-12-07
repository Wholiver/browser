import Foundation
import SwiftData

extension ModelConfiguration {
    private static let containerLock = NSLock()
    private static var cachedPersistentContainer: ModelContainer?

    /// Shared model configuration for the main Vellum database
    static func vellumDatabase(isPrivate: Bool = false) -> ModelConfiguration {
        if isPrivate {
            return ModelConfiguration(isStoredInMemoryOnly: true)
        } else {
            return ModelConfiguration(
                "VellumData",
                schema: Schema([TabContainer.self, History.self, Download.self]),
                url: URL.applicationSupportDirectory.appending(path: "Vellum/VellumData.sqlite")
            )
        }
    }

    /// Returns a shared persistent ModelContainer for normal windows or an isolated in-memory container for private mode.
    static func createVellumContainer(isPrivate: Bool = false) throws -> ModelContainer {
        if isPrivate {
            return try ModelContainer(
                for: TabContainer.self, History.self, Download.self,
                configurations: vellumDatabase(isPrivate: true)
            )
        }

        containerLock.lock()
        defer { containerLock.unlock() }

        if let existing = cachedPersistentContainer {
            return existing
        }

        let created = try ModelContainer(
            for: TabContainer.self, History.self, Download.self,
            configurations: vellumDatabase(isPrivate: false)
        )
        cachedPersistentContainer = created
        return created
    }
}
