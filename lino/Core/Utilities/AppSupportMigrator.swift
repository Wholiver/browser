import Foundation

/// Migrates Application Support data from older brand/codename folders to Lino.
enum AppSupportMigrator {
    static let currentDirectoryName = "Lino"
    /// Historical folders: Vellum (codename) and Llino (misspelled brand window).
    static let legacyDirectoryNames = ["Llino", "Vellum"]

    @discardableResult
    static func migrateIfNeeded(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let current = base.appendingPathComponent(currentDirectoryName, isDirectory: true)

        if !fileManager.fileExists(atPath: current.path) {
            for legacyName in legacyDirectoryNames {
                let legacy = base.appendingPathComponent(legacyName, isDirectory: true)
                guard fileManager.fileExists(atPath: legacy.path) else { continue }
                do {
                    try fileManager.moveItem(at: legacy, to: current)
                    break
                } catch {
                    // Fall back to creating the current path; avoid crashing launch on migration failure.
                }
            }
        }

        try? fileManager.createDirectory(at: current, withIntermediateDirectories: true)
        return current
    }
}
