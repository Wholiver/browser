import AppKit
import Foundation
import os.log
import SQLite3
import SwiftData
import UniformTypeIdentifiers

private let logger = Logger(subsystem: "com.vellumbrowser.lino", category: "BrowserImporterService")

final class BrowserImporterService {
    static let shared = BrowserImporterService()

    private let fileManager: FileManager
    private let homeDirectory: URL

    init(fileManager: FileManager = .default, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.fileManager = fileManager
        self.homeDirectory = homeDirectory
    }

    // MARK: - Detection & Reading

    private static let maxImportedHistoryItems = 5_000

    func detectStatus(for source: ImportBrowserSource) -> BrowserDetectionStatus {
        switch source {
        case .arc:
            let url = arcSidebarURL
            guard fileManager.fileExists(atPath: url.path) else { return .notInstalled }
            guard let payload = try? loadArcPayload() else { return .empty }
            return status(from: payload)

        case .chrome:
            let dirs = chromeProfileDirectories
            guard !dirs.isEmpty else { return .notInstalled }
            guard let payload = try? loadChromePayload() else { return .empty }
            return status(from: payload)

        case .safari:
            let bookmarks: [ImportedBookmarkItem]
            var bookmarksNeedPermission = false
            do {
                let data = try Data(contentsOf: safariBookmarksURL)
                bookmarks = try parseSafariBookmarks(data: data)
            } catch let error as NSError {
                bookmarks = []
                if Self.isPermissionError(error) {
                    bookmarksNeedPermission = true
                } else if !isSafariInstalled {
                    return .notInstalled
                } else {
                    bookmarksNeedPermission = true
                }
            }

            let history = (try? parseSafariHistoryDatabase(at: safariHistoryURL)) ?? []
            if bookmarks.isEmpty && history.isEmpty {
                return bookmarksNeedPermission ? .needsPermission : .empty
            }
            return .available(bookmarks: bookmarks.count, history: history.count, spaceCount: nil)

        case .firefox:
            guard let placesURL = findFirefoxPlacesURL() else {
                let appSupport = firefoxBaseURL
                return fileManager.fileExists(atPath: appSupport.path) ? .empty : .notInstalled
            }
            guard let payload = try? loadFirefoxPayload(from: placesURL) else { return .empty }
            return status(from: payload)
        }
    }

    private func status(from payload: BrowserImportPayload) -> BrowserDetectionStatus {
        guard payload.totalItemCount > 0 else { return .empty }
        return .available(
            bookmarks: payload.bookmarkCount,
            history: payload.historyCount,
            spaceCount: payload.source == .arc ? payload.spaces.count : nil
        )
    }

    private var isSafariInstalled: Bool {
        fileManager.fileExists(atPath: "/Applications/Safari.app")
            || fileManager.fileExists(
                atPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
            )
    }

    func loadPayload(for source: ImportBrowserSource, customFileURL: URL? = nil) throws -> BrowserImportPayload {
        if let customFileURL {
            let items = try loadItems(fromFile: customFileURL)
            let bundle = ImportedSpaceBundle(
                name: source.defaultSpaceName,
                emoji: source.defaultEmoji,
                items: items
            )
            let history: [ImportedHistoryItem]
            if source == .safari {
                history = (try? parseSafariHistoryDatabase(at: safariHistoryURL)) ?? []
            } else {
                history = []
            }
            return BrowserImportPayload(
                source: source,
                spaces: items.isEmpty ? [] : [bundle],
                history: history
            )
        }

        switch source {
        case .arc:
            return try loadArcPayload()
        case .chrome:
            return try loadChromePayload()
        case .safari:
            return try loadSafariPayload()
        case .firefox:
            return try loadFirefoxPayload()
        }
    }

    func loadItems(fromFile url: URL) throws -> [ImportedBookmarkItem] {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let data = try Data(contentsOf: url)
        let ext = url.pathExtension.lowercased()
        if ext == "plist" {
            return try parseSafariBookmarks(data: data)
        }
        if ext == "html" || ext == "htm" {
            return parseHTMLBookmarks(data: data)
        }
        if ext == "sqlite" || ext == "db" {
            return try parseFirefoxPlacesDatabase(at: url)
        }
        if let jsonItems = try? parseChromeBookmarks(data: data), !jsonItems.isEmpty {
            return jsonItems
        }
        if let plistItems = try? parseSafariBookmarks(data: data), !plistItems.isEmpty {
            return plistItems
        }
        return parseHTMLBookmarks(data: data)
    }

    @MainActor
    func requestSafariBookmarkAccess() -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.string("Select Safari Data")
        panel.message = L10n.string(
            "Choose Safari's Bookmarks.plist (History.db is imported automatically when readable)."
        )
        panel.prompt = L10n.string("Import")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.showsHiddenFiles = true
        panel.allowedContentTypes = [.propertyList, .html]
        panel.directoryURL = safariBookmarksURL.deletingLastPathComponent()

        let response = panel.runModal()
        return response == .OK ? panel.url : nil
    }

    @MainActor
    func requestHTMLBookmarkFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = L10n.string("Import Bookmarks File")
        panel.message = L10n.string("Select an HTML bookmarks file exported from any browser.")
        panel.prompt = L10n.string("Import")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.html]
        panel.directoryURL = homeDirectory.appendingPathComponent("Desktop")

        let response = panel.runModal()
        return response == .OK ? panel.url : nil
    }

    // MARK: - Persistence into SwiftData

    @MainActor
    @discardableResult
    func applyImport(
        payloads: [BrowserImportPayload],
        destination: ImportDestinationMode,
        in context: ModelContext,
        progress: (@MainActor (Double) -> Void)? = nil
    ) async throws -> BrowserImportSummary {
        var createdSpacesCount = 0
        var importedItemsCount = 0
        var importedHistoryCount = 0
        var skippedDuplicatesCount = 0
        var primaryTargetID: UUID?

        let totalUnits = max(1, payloads.reduce(0) { $0 + $1.totalItemCount })
        var completedUnits = 0
        let report: @MainActor (Int) async -> Void = { delta in
            completedUnits += delta
            progress?(min(1, Double(completedUnits) / Double(totalUnits)))
            if completedUnits == delta || completedUnits % 48 == 0 || completedUnits >= totalUnits {
                await Task.yield()
            }
        }
        progress?(0)

        let existingContainers = (try? context.fetch(
            FetchDescriptor<TabContainer>(sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)])
        )) ?? []

        switch destination {
        case .separateSpaces:
            for payload in payloads {
                try Task.checkCancellation()
                var targets: [TabContainer] = []
                for bundle in payload.spaces where !bundle.items.isEmpty {
                    let container = createContainer(
                        name: bundle.name,
                        emoji: bundle.emoji,
                        in: context
                    )
                    createdSpacesCount += 1
                    targets.append(container)
                    let stats = try await appendItems(
                        bundle.items,
                        to: container,
                        in: context,
                        onStep: report
                    )
                    importedItemsCount += stats.imported
                    skippedDuplicatesCount += stats.skipped
                }

                if targets.isEmpty, !payload.history.isEmpty {
                    let container = createContainer(
                        name: payload.source.defaultSpaceName,
                        emoji: payload.source.defaultEmoji,
                        in: context
                    )
                    createdSpacesCount += 1
                    targets.append(container)
                }

                if let container = targets.first {
                    if primaryTargetID == nil {
                        primaryTargetID = container.id
                    }
                    let historyStats = try await appendHistory(
                        payload.history,
                        to: container,
                        in: context,
                        onStep: report
                    )
                    importedHistoryCount += historyStats.imported
                    skippedDuplicatesCount += historyStats.skipped
                }
            }

        case .mergedNewSpace(let rawName, let rawEmoji):
            let allItems = payloads.flatMap { $0.spaces.flatMap(\.items) }
            let allHistory = payloads.flatMap(\.history)
            if !allItems.isEmpty || !allHistory.isEmpty {
                let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalName = cleanName.isEmpty ? L10n.string("Imported") : cleanName
                let finalEmoji = rawEmoji.isEmpty ? "📦" : rawEmoji
                let container = createContainer(name: finalName, emoji: finalEmoji, in: context)
                createdSpacesCount = 1
                primaryTargetID = container.id
                let stats = try await appendItems(allItems, to: container, in: context, onStep: report)
                importedItemsCount = stats.imported
                skippedDuplicatesCount = stats.skipped
                let historyStats = try await appendHistory(
                    allHistory,
                    to: container,
                    in: context,
                    onStep: report
                )
                importedHistoryCount = historyStats.imported
                skippedDuplicatesCount += historyStats.skipped
            }

        case .existingSpace(let containerID):
            guard let targetContainer = existingContainers.first(where: { $0.id == containerID }) else {
                throw BrowserImporterError.destinationSpaceMissing
            }
            primaryTargetID = targetContainer.id
            let allItems = payloads.flatMap { $0.spaces.flatMap(\.items) }
            let allHistory = payloads.flatMap(\.history)
            let stats = try await appendItems(allItems, to: targetContainer, in: context, onStep: report)
            importedItemsCount = stats.imported
            skippedDuplicatesCount = stats.skipped
            let historyStats = try await appendHistory(
                allHistory,
                to: targetContainer,
                in: context,
                onStep: report
            )
            importedHistoryCount = historyStats.imported
            skippedDuplicatesCount += historyStats.skipped
        }

        try context.save()
        progress?(1)

        NotificationCenter.default.post(
            name: .browserDataDidImport,
            object: nil,
            userInfo: primaryTargetID.map { ["preferredContainerId": $0] }
        )

        return BrowserImportSummary(
            createdSpacesCount: createdSpacesCount,
            importedItemsCount: importedItemsCount,
            importedHistoryCount: importedHistoryCount,
            skippedDuplicatesCount: skippedDuplicatesCount,
            primaryTargetContainerID: primaryTargetID
        )
    }

    @MainActor
    private func createContainer(name: String, emoji: String, in context: ModelContext) -> TabContainer {
        let container = TabContainer(name: name, emoji: emoji, isEphemeral: false)
        context.insert(container)
        let env = SpaceEnvironmentSettings.defaultSettings(for: container.id)
        SettingsStore.shared.setEnvironmentSettings(env, for: container.id)
        return container
    }

    @MainActor
    private func appendItems(
        _ items: [ImportedBookmarkItem],
        to container: TabContainer,
        in context: ModelContext,
        onStep: (@MainActor (Int) async -> Void)? = nil
    ) async throws -> (imported: Int, skipped: Int) {
        var seenURLs = Set(container.tabs.map { Self.normalizedURLKey($0.url) })
        var nextOrder = (container.tabs.map(\.order).max() ?? -1) + 1
        var imported = 0
        var skipped = 0

        for item in items {
            try Task.checkCancellation()
            let key = Self.normalizedURLKey(item.url)
            if seenURLs.contains(key) {
                skipped += 1
                await onStep?(1)
                continue
            }
            seenURLs.insert(key)

            let tab = Tab(
                url: item.url,
                title: item.title.isEmpty ? (item.url.host ?? item.url.absoluteString) : item.title,
                container: container,
                type: item.isFavorite ? .fav : .pinned,
                order: nextOrder,
                tabManager: nil,
                isPrivate: false
            )
            nextOrder += 1
            context.insert(tab)
            container.tabs.append(tab)
            imported += 1
            await onStep?(1)
        }

        return (imported, skipped)
    }

    @MainActor
    private func appendHistory(
        _ items: [ImportedHistoryItem],
        to container: TabContainer,
        in context: ModelContext,
        onStep: (@MainActor (Int) async -> Void)? = nil
    ) async throws -> (imported: Int, skipped: Int) {
        guard !items.isEmpty else { return (0, 0) }

        let containerId = container.id
        let existing = (try? context.fetch(
            FetchDescriptor<History>(
                predicate: #Predicate { history in
                    history.container?.id == containerId
                }
            )
        )) ?? []
        var seenURLs = Set(existing.map { Self.normalizedURLKey($0.url) })
        var imported = 0
        var skipped = 0

        for item in items {
            try Task.checkCancellation()
            let key = Self.normalizedURLKey(item.url)
            if seenURLs.contains(key) {
                skipped += 1
                await onStep?(1)
                continue
            }
            seenURLs.insert(key)

            let title = item.title.isEmpty ? (item.url.host ?? item.url.absoluteString) : item.title
            let faviconURL = FaviconService.shared.faviconURL(for: item.url.host ?? "") ?? item.url
            context.insert(History(
                url: item.url,
                title: title,
                faviconURL: faviconURL,
                createdAt: item.lastAccessedAt,
                lastAccessedAt: item.lastAccessedAt,
                visitCount: max(item.visitCount, 1),
                container: container
            ))
            imported += 1
            await onStep?(1)
        }

        return (imported, skipped)
    }

    private static func normalizedURLKey(_ url: URL) -> String {
        url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Arc

    private var arcSidebarURL: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/Arc/StorableSidebar.json")
    }

    private func loadArcPayload() throws -> BrowserImportPayload {
        let url = arcSidebarURL
        guard fileManager.fileExists(atPath: url.path) else {
            throw BrowserImporterError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url)
        let root = try JSONDecoder().decode(Root.self, from: data)
        let result = inspectItems(root)

        var spaces: [ImportedSpaceBundle] = []
        let favTabs: [ImportedBookmarkItem] = result.cleanTabs.compactMap { tab in
            guard result.favs.contains(tab.parentID),
                  let parsedURL = Self.validWebURL(from: tab.urlString)
            else { return nil }
            return ImportedBookmarkItem(title: tab.title, url: parsedURL, isFavorite: true)
        }

        for (index, cleanSpace) in result.cleanSpaces.enumerated() {
            var items: [ImportedBookmarkItem] = []
            if index == 0 {
                items.append(contentsOf: favTabs)
            }
            for tab in result.cleanTabs where cleanSpace.containerIDs.contains(tab.parentID) {
                if let parsedURL = Self.validWebURL(from: tab.urlString) {
                    items.append(ImportedBookmarkItem(title: tab.title, url: parsedURL, isFavorite: false))
                }
            }
            if !items.isEmpty {
                spaces.append(ImportedSpaceBundle(
                    name: cleanSpace.title ?? "Arc",
                    emoji: cleanSpace.emoji ?? "🌈",
                    items: items
                ))
            }
        }

        if spaces.isEmpty && !favTabs.isEmpty {
            spaces.append(ImportedSpaceBundle(name: "Arc", emoji: "🌈", items: favTabs))
        }

        return BrowserImportPayload(source: .arc, spaces: spaces)
    }

    // MARK: - Chrome

    private var chromeBaseURL: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/Google/Chrome")
    }

    private var chromeProfileDirectories: [URL] {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: chromeBaseURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return entries.filter { dir in
            let name = dir.lastPathComponent
            let isProfile = name == "Default" || name.hasPrefix("Profile ")
            let hasBookmarks = fileManager.fileExists(atPath: dir.appendingPathComponent("Bookmarks").path)
            let hasHistory = fileManager.fileExists(atPath: dir.appendingPathComponent("History").path)
            return isProfile && (hasBookmarks || hasHistory)
        }
        .sorted { lhs, rhs in
            if lhs.lastPathComponent == "Default" { return true }
            if rhs.lastPathComponent == "Default" { return false }
            return lhs.lastPathComponent < rhs.lastPathComponent
        }
    }

    private func loadChromePayload() throws -> BrowserImportPayload {
        let profileDirs = chromeProfileDirectories
        guard !profileDirs.isEmpty else {
            throw BrowserImporterError.fileNotFound(chromeBaseURL.path)
        }

        var combined: [ImportedBookmarkItem] = []
        var history: [ImportedHistoryItem] = []
        for dir in profileDirs {
            let bookmarkURL = dir.appendingPathComponent("Bookmarks")
            if let data = try? Data(contentsOf: bookmarkURL),
               let items = try? parseChromeBookmarks(data: data)
            {
                combined.append(contentsOf: items)
            }

            let historyURL = dir.appendingPathComponent("History")
            if let items = try? parseChromeHistoryDatabase(at: historyURL) {
                history.append(contentsOf: items)
            }
        }

        history = Self.deduplicatedHistory(history)
        let bundle = ImportedSpaceBundle(name: "Chrome", emoji: "🌐", items: combined)
        return BrowserImportPayload(
            source: .chrome,
            spaces: combined.isEmpty ? [] : [bundle],
            history: history
        )
    }

    func parseChromeBookmarks(data: Data) throws -> [ImportedBookmarkItem] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any]
        else {
            throw BrowserImporterError.invalidFormat("Missing Chrome bookmarks roots")
        }

        var items: [ImportedBookmarkItem] = []
        var favoriteCount = 0
        let maxFavorites = 8

        func walkNode(_ node: [String: Any], inBookmarkBar: Bool) {
            let type = node["type"] as? String
            if type == "url", let urlStr = node["url"] as? String, let url = Self.validWebURL(from: urlStr) {
                let title = (node["name"] as? String) ?? url.host ?? urlStr
                let isFav = inBookmarkBar && favoriteCount < maxFavorites
                if isFav { favoriteCount += 1 }
                items.append(ImportedBookmarkItem(title: title, url: url, isFavorite: isFav))
            } else if let children = node["children"] as? [[String: Any]] {
                for child in children {
                    walkNode(child, inBookmarkBar: inBookmarkBar)
                }
            }
        }

        if let bar = roots["bookmark_bar"] as? [String: Any] {
            walkNode(bar, inBookmarkBar: true)
        }
        if let other = roots["other"] as? [String: Any] {
            walkNode(other, inBookmarkBar: false)
        }
        if let synced = roots["synced"] as? [String: Any] {
            walkNode(synced, inBookmarkBar: false)
        }

        return items
    }

    // MARK: - Safari

    private var safariBookmarksURL: URL {
        homeDirectory.appendingPathComponent("Library/Safari/Bookmarks.plist")
    }

    private var safariHistoryURL: URL {
        homeDirectory.appendingPathComponent("Library/Safari/History.db")
    }

    private func loadSafariPayload() throws -> BrowserImportPayload {
        let url = safariBookmarksURL
        var items: [ImportedBookmarkItem] = []
        var bookmarkError: Error?

        do {
            let data = try Data(contentsOf: url)
            items = try parseSafariBookmarks(data: data)
        } catch let error as NSError {
            bookmarkError = error
            if Self.isPermissionError(error) {
                // History may still be readable without Full Disk Access.
            } else if !fileManager.fileExists(atPath: url.path) {
                bookmarkError = BrowserImporterError.fileNotFound(url.path)
            }
        }

        let history = (try? parseSafariHistoryDatabase(at: safariHistoryURL)) ?? []
        if items.isEmpty && history.isEmpty {
            if let nsError = bookmarkError as? NSError, Self.isPermissionError(nsError) {
                throw BrowserImporterError.permissionDenied(url.path)
            }
            if let bookmarkError {
                throw bookmarkError
            }
            throw BrowserImporterError.fileNotFound(url.path)
        }

        let bundle = ImportedSpaceBundle(name: "Safari", emoji: "🧭", items: items)
        return BrowserImportPayload(
            source: .safari,
            spaces: items.isEmpty ? [] : [bundle],
            history: history
        )
    }

    func parseSafariBookmarks(data: Data) throws -> [ImportedBookmarkItem] {
        guard let root = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw BrowserImporterError.invalidFormat("Expected dictionary at Safari plist root")
        }

        var items: [ImportedBookmarkItem] = []
        var favoriteCount = 0
        let maxFavorites = 8

        func walkNode(_ node: [String: Any], inFavoritesBar: Bool) {
            let bookmarkType = node["WebBookmarkType"] as? String
            let nodeTitle = node["Title"] as? String
            let isBar = inFavoritesBar || nodeTitle == "BookmarksBar"

            if bookmarkType == "WebBookmarkTypeLeaf",
               let urlStr = node["URLString"] as? String,
               let url = Self.validWebURL(from: urlStr)
            {
                let uriDict = node["URIDictionary"] as? [String: Any]
                let title = (uriDict?["title"] as? String) ?? nodeTitle ?? url.host ?? urlStr
                let isFav = isBar && favoriteCount < maxFavorites
                if isFav { favoriteCount += 1 }
                items.append(ImportedBookmarkItem(title: title, url: url, isFavorite: isFav))
            } else if let children = node["Children"] as? [[String: Any]] {
                for child in children {
                    walkNode(child, inFavoritesBar: isBar)
                }
            }
        }

        walkNode(root, inFavoritesBar: false)
        return items
    }

    // MARK: - Firefox

    private var firefoxBaseURL: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/Firefox")
    }

    private func findFirefoxPlacesURL() -> URL? {
        let profilesIniURL = firefoxBaseURL.appendingPathComponent("profiles.ini")
        if let iniContent = try? String(contentsOf: profilesIniURL, encoding: .utf8) {
            var currentPath: String?
            var isRelative = true
            var isDefault = false
            var fallbackPath: String?
            var fallbackRelative = true

            func flushSection() -> URL? {
                guard let path = currentPath else { return nil }
                let resolved = isRelative
                    ? firefoxBaseURL.appendingPathComponent(path)
                    : URL(fileURLWithPath: path)
                let places = resolved.appendingPathComponent("places.sqlite")
                if isDefault && fileManager.fileExists(atPath: places.path) {
                    return places
                }
                if fallbackPath == nil && fileManager.fileExists(atPath: places.path) {
                    fallbackPath = path
                    fallbackRelative = isRelative
                }
                return nil
            }

            for rawLine in iniContent.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.hasPrefix("[") && line.hasSuffix("]") {
                    if let matched = flushSection() {
                        return matched
                    }
                    currentPath = nil
                    isRelative = true
                    isDefault = false
                } else if let eqIndex = line.firstIndex(of: "=") {
                    let key = String(line[..<eqIndex]).trimmingCharacters(in: .whitespaces)
                    let value = String(line[line.index(after: eqIndex)...]).trimmingCharacters(in: .whitespaces)
                    if key == "Path" {
                        currentPath = value
                    } else if key == "IsRelative" {
                        isRelative = value == "1"
                    } else if key == "Default", value == "1" || currentPath != nil {
                        // Both Default=1 (Profile section) and Default=<path> (Install section)
                        if value == "1" {
                            isDefault = true
                        } else if currentPath == nil {
                            let candidate = firefoxBaseURL.appendingPathComponent(value).appendingPathComponent("places.sqlite")
                            if fileManager.fileExists(atPath: candidate.path) {
                                return candidate
                            }
                        }
                    }
                }
            }

            if let matched = flushSection() {
                return matched
            }
            if let fallbackPath {
                let resolved = fallbackRelative
                    ? firefoxBaseURL.appendingPathComponent(fallbackPath)
                    : URL(fileURLWithPath: fallbackPath)
                let places = resolved.appendingPathComponent("places.sqlite")
                if fileManager.fileExists(atPath: places.path) {
                    return places
                }
            }
        }

        let profilesDir = firefoxBaseURL.appendingPathComponent("Profiles")
        if let entries = try? fileManager.contentsOfDirectory(
            at: profilesDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries {
                let places = entry.appendingPathComponent("places.sqlite")
                if fileManager.fileExists(atPath: places.path) {
                    return places
                }
            }
        }

        return nil
    }

    private func loadFirefoxPayload() throws -> BrowserImportPayload {
        guard let placesURL = findFirefoxPlacesURL() else {
            throw BrowserImporterError.fileNotFound(firefoxBaseURL.path)
        }
        return try loadFirefoxPayload(from: placesURL)
    }

    private func loadFirefoxPayload(from placesURL: URL) throws -> BrowserImportPayload {
        let items = try parseFirefoxPlacesDatabase(at: placesURL)
        let history = (try? parseFirefoxHistoryDatabase(at: placesURL)) ?? []
        let bundle = ImportedSpaceBundle(name: "Firefox", emoji: "🦊", items: items)
        return BrowserImportPayload(
            source: .firefox,
            spaces: items.isEmpty ? [] : [bundle],
            history: history
        )
    }

    func parseFirefoxPlacesDatabase(at sourceURL: URL) throws -> [ImportedBookmarkItem] {
        try withCopiedSQLiteDatabase(at: sourceURL) { db in
            let query = """
            SELECT
                COALESCE(b.title, p.title, p.url) AS title,
                p.url AS url,
                COALESCE(parent_node.guid, '') AS parent_guid
            FROM moz_bookmarks b
            JOIN moz_places p ON b.fk = p.id
            LEFT JOIN moz_bookmarks parent_node ON b.parent = parent_node.id
            WHERE b.type = 1
              AND (p.url LIKE 'http://%' OR p.url LIKE 'https://%')
            ORDER BY b.parent ASC, b.position ASC;
            """

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                let message = String(cString: sqlite3_errmsg(db))
                throw BrowserImporterError.sqliteFailure(message)
            }
            defer { sqlite3_finalize(stmt) }

            var items: [ImportedBookmarkItem] = []
            var favoriteCount = 0
            let maxFavorites = 8

            while sqlite3_step(stmt) == SQLITE_ROW {
                let titlePtr = sqlite3_column_text(stmt, 0)
                let urlPtr = sqlite3_column_text(stmt, 1)
                let guidPtr = sqlite3_column_text(stmt, 2)

                guard let urlPtr else { continue }
                let urlStr = String(cString: urlPtr)
                guard let url = Self.validWebURL(from: urlStr) else { continue }

                let title = titlePtr.map { String(cString: $0) } ?? (url.host ?? urlStr)
                let parentGuid = guidPtr.map { String(cString: $0) } ?? ""
                let isToolbar = parentGuid == "toolbar_____"
                let isFav = isToolbar && favoriteCount < maxFavorites
                if isFav { favoriteCount += 1 }

                items.append(ImportedBookmarkItem(title: title, url: url, isFavorite: isFav))
            }

            return items
        }
    }

    func parseFirefoxHistoryDatabase(at sourceURL: URL) throws -> [ImportedHistoryItem] {
        try withCopiedSQLiteDatabase(at: sourceURL) { db in
            let query = """
            SELECT
                p.url,
                COALESCE(p.title, '') AS title,
                COALESCE(p.visit_count, 0) AS visit_count,
                COALESCE(p.last_visit_date, 0) AS last_visit_date
            FROM moz_places p
            WHERE COALESCE(p.visit_count, 0) > 0
              AND COALESCE(p.hidden, 0) = 0
              AND (p.url LIKE 'http://%' OR p.url LIKE 'https://%')
            ORDER BY p.last_visit_date DESC
            LIMIT \(Self.maxImportedHistoryItems);
            """

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                let message = String(cString: sqlite3_errmsg(db))
                throw BrowserImporterError.sqliteFailure(message)
            }
            defer { sqlite3_finalize(stmt) }

            var items: [ImportedHistoryItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let urlPtr = sqlite3_column_text(stmt, 0) else { continue }
                let urlStr = String(cString: urlPtr)
                guard let url = Self.validWebURL(from: urlStr) else { continue }

                let titlePtr = sqlite3_column_text(stmt, 1)
                let title = titlePtr.map { String(cString: $0) } ?? ""
                let visitCount = Int(sqlite3_column_int(stmt, 2))
                let lastVisitMicros = sqlite3_column_int64(stmt, 3)
                let lastAccessed = lastVisitMicros > 0
                    ? Date(timeIntervalSince1970: TimeInterval(lastVisitMicros) / 1_000_000)
                    : Date()

                items.append(ImportedHistoryItem(
                    title: title,
                    url: url,
                    visitCount: max(visitCount, 1),
                    lastAccessedAt: lastAccessed
                ))
            }
            return items
        }
    }

    func parseChromeHistoryDatabase(at sourceURL: URL) throws -> [ImportedHistoryItem] {
        try withCopiedSQLiteDatabase(at: sourceURL) { db in
            let query = """
            SELECT url, COALESCE(title, ''), visit_count, last_visit_time
            FROM urls
            WHERE hidden = 0
              AND visit_count > 0
              AND (url LIKE 'http://%' OR url LIKE 'https://%')
            ORDER BY last_visit_time DESC
            LIMIT \(Self.maxImportedHistoryItems);
            """

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                let message = String(cString: sqlite3_errmsg(db))
                throw BrowserImporterError.sqliteFailure(message)
            }
            defer { sqlite3_finalize(stmt) }

            var items: [ImportedHistoryItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let urlPtr = sqlite3_column_text(stmt, 0) else { continue }
                let urlStr = String(cString: urlPtr)
                guard let url = Self.validWebURL(from: urlStr) else { continue }

                let titlePtr = sqlite3_column_text(stmt, 1)
                let title = titlePtr.map { String(cString: $0) } ?? ""
                let visitCount = Int(sqlite3_column_int(stmt, 2))
                let chromeTime = sqlite3_column_int64(stmt, 3)

                items.append(ImportedHistoryItem(
                    title: title,
                    url: url,
                    visitCount: max(visitCount, 1),
                    lastAccessedAt: Self.dateFromChromeTime(chromeTime)
                ))
            }
            return items
        }
    }

    func parseSafariHistoryDatabase(at sourceURL: URL) throws -> [ImportedHistoryItem] {
        try withCopiedSQLiteDatabase(at: sourceURL) { db in
            let query = """
            SELECT
                hi.url,
                COALESCE((
                    SELECT hv.title
                    FROM history_visits hv
                    WHERE hv.history_item = hi.id
                      AND hv.title IS NOT NULL
                      AND hv.title != ''
                    ORDER BY hv.visit_time DESC
                    LIMIT 1
                ), '') AS title,
                COALESCE(hi.visit_count, 0) AS visit_count,
                COALESCE((
                    SELECT MAX(hv.visit_time)
                    FROM history_visits hv
                    WHERE hv.history_item = hi.id
                ), 0) AS last_visit
            FROM history_items hi
            WHERE hi.url LIKE 'http://%' OR hi.url LIKE 'https://%'
            ORDER BY last_visit DESC
            LIMIT \(Self.maxImportedHistoryItems);
            """

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                let message = String(cString: sqlite3_errmsg(db))
                throw BrowserImporterError.sqliteFailure(message)
            }
            defer { sqlite3_finalize(stmt) }

            var items: [ImportedHistoryItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let urlPtr = sqlite3_column_text(stmt, 0) else { continue }
                let urlStr = String(cString: urlPtr)
                guard let url = Self.validWebURL(from: urlStr) else { continue }

                let titlePtr = sqlite3_column_text(stmt, 1)
                let title = titlePtr.map { String(cString: $0) } ?? ""
                let visitCount = Int(sqlite3_column_int(stmt, 2))
                let lastVisit = sqlite3_column_double(stmt, 3)
                let lastAccessed = lastVisit > 0
                    ? Date(timeIntervalSinceReferenceDate: lastVisit)
                    : Date()

                items.append(ImportedHistoryItem(
                    title: title,
                    url: url,
                    visitCount: max(visitCount, 1),
                    lastAccessedAt: lastAccessed
                ))
            }
            return items
        }
    }

    // MARK: - Netscape HTML Fallback

    func parseHTMLBookmarks(data: Data) -> [ImportedBookmarkItem] {
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .unicode) else {
            return []
        }

        let pattern = #"<A\s+[^>]*HREF\s*=\s*"([^"]+)"[^>]*>(.*?)</A>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }

        let nsRange = NSRange(html.startIndex ..< html.endIndex, in: html)
        let matches = regex.matches(in: html, options: [], range: nsRange)

        var items: [ImportedBookmarkItem] = []
        for (index, match) in matches.enumerated() {
            guard match.numberOfRanges >= 3,
                  let urlRange = Range(match.range(at: 1), in: html),
                  let titleRange = Range(match.range(at: 2), in: html)
            else { continue }

            let rawURL = Self.decodeBasicHTMLEntities(String(html[urlRange]))
            guard let url = Self.validWebURL(from: rawURL) else { continue }

            let rawTitle = Self.decodeBasicHTMLEntities(String(html[titleRange]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let title = rawTitle.isEmpty ? (url.host ?? url.absoluteString) : rawTitle
            items.append(ImportedBookmarkItem(title: title, url: url, isFavorite: index < 8))
        }
        return items
    }

    // MARK: - Helpers

    private func withCopiedSQLiteDatabase<T>(
        at sourceURL: URL,
        perform: (OpaquePointer) throws -> T
    ) throws -> T {
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw BrowserImporterError.fileNotFound(sourceURL.path)
        }

        let tempDir = fileManager.temporaryDirectory
            .appendingPathComponent("lino-import-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempDir) }

        let tempDB = tempDir.appendingPathComponent(sourceURL.lastPathComponent)
        do {
            try fileManager.copyItem(at: sourceURL, to: tempDB)
        } catch let error as NSError {
            if Self.isPermissionError(error) {
                throw BrowserImporterError.permissionDenied(sourceURL.path)
            }
            throw error
        }

        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: sourceURL.path + suffix)
            if fileManager.fileExists(atPath: sidecar.path) {
                try? fileManager.copyItem(
                    at: sidecar,
                    to: URL(fileURLWithPath: tempDB.path + suffix)
                )
            }
        }

        var db: OpaquePointer?
        let openCode = sqlite3_open_v2(tempDB.path, &db, SQLITE_OPEN_READONLY, nil)
        guard openCode == SQLITE_OK, let db else {
            let message = db.flatMap { String(cString: sqlite3_errmsg($0)) }
                ?? "sqlite3_open_v2 failed (\(openCode))"
            if let db { sqlite3_close(db) }
            throw BrowserImporterError.sqliteFailure(message)
        }
        defer { sqlite3_close(db) }

        return try perform(db)
    }

    /// Chrome stores timestamps as microseconds since 1601-01-01 UTC.
    private static func dateFromChromeTime(_ value: Int64) -> Date {
        guard value > 0 else { return Date() }
        let windowsEpochToUnix: TimeInterval = 11_644_473_600
        return Date(timeIntervalSince1970: TimeInterval(value) / 1_000_000 - windowsEpochToUnix)
    }

    private static func deduplicatedHistory(_ items: [ImportedHistoryItem]) -> [ImportedHistoryItem] {
        var bestByURL: [String: ImportedHistoryItem] = [:]
        for item in items {
            let key = normalizedURLKey(item.url)
            if let existing = bestByURL[key] {
                if item.lastAccessedAt > existing.lastAccessedAt {
                    bestByURL[key] = ImportedHistoryItem(
                        title: item.title.isEmpty ? existing.title : item.title,
                        url: item.url,
                        visitCount: max(item.visitCount, existing.visitCount),
                        lastAccessedAt: item.lastAccessedAt
                    )
                } else if item.visitCount > existing.visitCount {
                    bestByURL[key] = ImportedHistoryItem(
                        title: existing.title.isEmpty ? item.title : existing.title,
                        url: existing.url,
                        visitCount: item.visitCount,
                        lastAccessedAt: existing.lastAccessedAt
                    )
                }
            } else {
                bestByURL[key] = item
            }
        }

        return Array(bestByURL.values)
            .sorted { $0.lastAccessedAt > $1.lastAccessedAt }
            .prefix(maxImportedHistoryItems)
            .map { $0 }
    }

    private static func validWebURL(from string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return nil
        }
        return url
    }

    private static func isPermissionError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && (error.code == Int(EPERM) || error.code == Int(EACCES)) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }

    private static func decodeBasicHTMLEntities(_ input: String) -> String {
        input
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}
