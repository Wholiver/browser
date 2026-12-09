import Foundation
import SwiftData

extension ModelConfiguration {
    private static let containerLock = NSLock()
    private static var cachedPersistentContainer: ModelContainer?

    /// Shared model configuration for the main Lino database
    static func linoDatabase(isPrivate: Bool = false) -> ModelConfiguration {
        if isPrivate {
            return ModelConfiguration(isStoredInMemoryOnly: true)
        } else {
            let supportDir = AppSupportMigrator.migrateIfNeeded()
            // Accept older store filenames from the Vellum codename / Llino misspelling eras.
            let currentStore = supportDir.appending(path: "LinoData.sqlite")
            let legacyStores = [
                supportDir.appending(path: "LlinoData.sqlite"),
                supportDir.appending(path: "VellumData.sqlite"),
            ]
            if !FileManager.default.fileExists(atPath: currentStore.path) {
                for legacyStore in legacyStores where FileManager.default.fileExists(atPath: legacyStore.path) {
                    try? FileManager.default.moveItem(at: legacyStore, to: currentStore)
                    for suffix in ["-shm", "-wal"] {
                        let legacySide = URL(fileURLWithPath: legacyStore.path + suffix)
                        let currentSide = URL(fileURLWithPath: currentStore.path + suffix)
                        if FileManager.default.fileExists(atPath: legacySide.path),
                           !FileManager.default.fileExists(atPath: currentSide.path)
                        {
                            try? FileManager.default.moveItem(at: legacySide, to: currentSide)
                        }
                    }
                    break
                }
            }
            return ModelConfiguration(
                "LinoData",
                schema: Schema([TabContainer.self, History.self, Download.self]),
                url: currentStore
            )
        }
    }

    /// Returns a shared persistent ModelContainer for normal windows or an isolated in-memory container for private mode.
    static func createLinoContainer(isPrivate: Bool = false) throws -> ModelContainer {
        if isPrivate {
            return try ModelContainer(
                for: TabContainer.self, History.self, Download.self,
                configurations: linoDatabase(isPrivate: true)
            )
        }

        containerLock.lock()
        defer { containerLock.unlock() }

        if let existing = cachedPersistentContainer {
            return existing
        }

        let created = try ModelContainer(
            for: TabContainer.self, History.self, Download.self,
            configurations: linoDatabase(isPrivate: false)
        )
        cachedPersistentContainer = created
        return created
    }
}
