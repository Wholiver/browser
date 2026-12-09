import Foundation
@testable import Lino
import SQLite3
import SwiftData
import Testing

struct BrowserImporterTests {
    @Test func parsesChromeBookmarksJSON() throws {
        let json = """
        {
          "roots": {
            "bookmark_bar": {
              "type": "folder",
              "children": [
                { "type": "url", "name": "Apple", "url": "https://www.apple.com" },
                { "type": "url", "name": "Internal", "url": "chrome://settings" },
                {
                  "type": "folder",
                  "name": "Dev",
                  "children": [
                    { "type": "url", "name": "GitHub", "url": "https://github.com" }
                  ]
                }
              ]
            },
            "other": {
              "type": "folder",
              "children": [
                { "type": "url", "name": "Swift", "url": "https://swift.org" }
              ]
            }
          }
        }
        """
        let data = try #require(json.data(using: .utf8))
        let items = try BrowserImporterService.shared.parseChromeBookmarks(data: data)

        #expect(items.count == 3)
        #expect(items[0].title == "Apple")
        #expect(items[0].isFavorite == true)
        #expect(items[1].title == "GitHub")
        #expect(items[1].isFavorite == true)
        #expect(items[2].title == "Swift")
        #expect(items[2].isFavorite == false)
    }

    @Test func parsesSafariBookmarksPlist() throws {
        let plist: [String: Any] = [
            "Title": "",
            "WebBookmarkType": "WebBookmarkTypeList",
            "Children": [
                [
                    "Title": "BookmarksBar",
                    "WebBookmarkType": "WebBookmarkTypeList",
                    "Children": [
                        [
                            "WebBookmarkType": "WebBookmarkTypeLeaf",
                            "URLString": "https://webkit.org",
                            "URIDictionary": ["title": "WebKit"]
                        ]
                    ]
                ],
                [
                    "Title": "BookmarksMenu",
                    "WebBookmarkType": "WebBookmarkTypeList",
                    "Children": [
                        [
                            "WebBookmarkType": "WebBookmarkTypeLeaf",
                            "URLString": "https://developer.apple.com",
                            "URIDictionary": ["title": "Apple Developer"]
                        ]
                    ]
                ]
            ]
        ]

        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let items = try BrowserImporterService.shared.parseSafariBookmarks(data: data)

        #expect(items.count == 2)
        #expect(items[0].title == "WebKit")
        #expect(items[0].isFavorite == true)
        #expect(items[1].title == "Apple Developer")
        #expect(items[1].isFavorite == false)
    }

    @Test func parsesFirefoxPlacesSQLite() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-places-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var db: OpaquePointer?
        #expect(sqlite3_open(tempURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT);
        CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER, parent INTEGER, position INTEGER, title TEXT, guid TEXT);
        INSERT INTO moz_bookmarks (id, type, fk, parent, position, title, guid) VALUES (1, 2, NULL, 0, 0, 'Toolbar', 'toolbar_____');
        INSERT INTO moz_bookmarks (id, type, fk, parent, position, title, guid) VALUES (2, 2, NULL, 0, 1, 'Menu', 'menu________');
        INSERT INTO moz_places (id, url, title) VALUES (10, 'https://mozilla.org', 'Mozilla');
        INSERT INTO moz_places (id, url, title) VALUES (11, 'https://rust-lang.org', 'Rust');
        INSERT INTO moz_bookmarks (id, type, fk, parent, position, title, guid) VALUES (3, 1, 10, 1, 0, 'Mozilla', 'bm1');
        INSERT INTO moz_bookmarks (id, type, fk, parent, position, title, guid) VALUES (4, 1, 11, 2, 0, 'Rust Lang', 'bm2');
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let items = try BrowserImporterService.shared.parseFirefoxPlacesDatabase(at: tempURL)
        #expect(items.count == 2)
        #expect(items[0].title == "Mozilla")
        #expect(items[0].isFavorite == true)
        #expect(items[1].title == "Rust Lang")
        #expect(items[1].isFavorite == false)
    }

    @Test func parsesChromeHistorySQLite() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-chrome-history-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var db: OpaquePointer?
        #expect(sqlite3_open(tempURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE urls (
            id INTEGER PRIMARY KEY,
            url LONGVARCHAR,
            title LONGVARCHAR,
            visit_count INTEGER DEFAULT 0,
            typed_count INTEGER DEFAULT 0,
            last_visit_time INTEGER,
            hidden INTEGER DEFAULT 0
        );
        INSERT INTO urls (url, title, visit_count, last_visit_time, hidden)
        VALUES ('https://example.com', 'Example', 4, 13254192000000000, 0);
        INSERT INTO urls (url, title, visit_count, last_visit_time, hidden)
        VALUES ('chrome://settings', 'Settings', 2, 13254193000000000, 0);
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let items = try BrowserImporterService.shared.parseChromeHistoryDatabase(at: tempURL)
        #expect(items.count == 1)
        #expect(items[0].title == "Example")
        #expect(items[0].visitCount == 4)
        #expect(items[0].url.absoluteString == "https://example.com")
    }

    @Test func parsesSafariHistorySQLite() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-safari-history-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var db: OpaquePointer?
        #expect(sqlite3_open(tempURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE history_items (
            id INTEGER PRIMARY KEY,
            url TEXT NOT NULL,
            domain_expansion TEXT,
            visit_count INTEGER NOT NULL,
            daily_visit_counts BLOB NOT NULL,
            weekly_visit_counts BLOB,
            autocomplete_triggers BLOB,
            should_recompute_derived_visit_counts INTEGER NOT NULL,
            visit_count_score INTEGER NOT NULL,
            status_code INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE history_visits (
            id INTEGER PRIMARY KEY,
            history_item INTEGER NOT NULL,
            visit_time REAL NOT NULL,
            title TEXT,
            load_successful BOOLEAN NOT NULL DEFAULT 1,
            http_non_get BOOLEAN NOT NULL DEFAULT 0,
            synthesized BOOLEAN NOT NULL DEFAULT 0,
            redirect_source INTEGER,
            redirect_destination INTEGER,
            origin INTEGER NOT NULL DEFAULT 0,
            generation INTEGER NOT NULL DEFAULT 0,
            attributes INTEGER NOT NULL DEFAULT 0,
            score INTEGER NOT NULL DEFAULT 0
        );
        INSERT INTO history_items (
            id, url, visit_count, daily_visit_counts,
            should_recompute_derived_visit_counts, visit_count_score
        ) VALUES (1, 'https://webkit.org', 3, X'', 0, 0);
        INSERT INTO history_visits (history_item, visit_time, title)
        VALUES (1, 700000000.0, 'WebKit');
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let items = try BrowserImporterService.shared.parseSafariHistoryDatabase(at: tempURL)
        #expect(items.count == 1)
        #expect(items[0].title == "WebKit")
        #expect(items[0].visitCount == 3)
        #expect(items[0].url.absoluteString == "https://webkit.org")
    }

    @Test func parsesFirefoxHistorySQLite() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test-ff-history-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var db: OpaquePointer?
        #expect(sqlite3_open(tempURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE moz_places (
            id INTEGER PRIMARY KEY,
            url TEXT,
            title TEXT,
            visit_count INTEGER,
            hidden INTEGER,
            last_visit_date INTEGER
        );
        INSERT INTO moz_places (url, title, visit_count, hidden, last_visit_date)
        VALUES ('https://mozilla.org', 'Mozilla', 5, 0, 1609459200000000);
        INSERT INTO moz_places (url, title, visit_count, hidden, last_visit_date)
        VALUES ('about:config', 'Config', 2, 0, 1609459300000000);
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let items = try BrowserImporterService.shared.parseFirefoxHistoryDatabase(at: tempURL)
        #expect(items.count == 1)
        #expect(items[0].title == "Mozilla")
        #expect(items[0].visitCount == 5)
    }

    @MainActor
    @Test func importsHistoryAlongsideBookmarks() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: TabContainer.self, History.self, Download.self, configurations: config)
        let context = ModelContext(container)

        let payload = BrowserImportPayload(
            source: .chrome,
            spaces: [
                ImportedSpaceBundle(
                    name: "Chrome",
                    emoji: "🌐",
                    items: [
                        ImportedBookmarkItem(
                            title: "Pinned",
                            url: URL(string: "https://example.com/pin")!,
                            isFavorite: true
                        )
                    ]
                )
            ],
            history: [
                ImportedHistoryItem(
                    title: "Visited",
                    url: URL(string: "https://example.com/history")!,
                    visitCount: 3,
                    lastAccessedAt: Date(timeIntervalSince1970: 1_700_000_000)
                ),
                ImportedHistoryItem(
                    title: "Pinned Dup",
                    url: URL(string: "https://example.com/pin")!,
                    visitCount: 1,
                    lastAccessedAt: Date()
                )
            ]
        )

        let summary = try await BrowserImporterService.shared.applyImport(
            payloads: [payload],
            destination: .separateSpaces,
            in: context
        )

        #expect(summary.createdSpacesCount == 1)
        #expect(summary.importedItemsCount == 1)
        #expect(summary.importedHistoryCount == 2)
        #expect(summary.totalImportedCount == 3)

        let histories = try context.fetch(FetchDescriptor<History>())
        #expect(histories.count == 2)
        #expect(histories.contains(where: { $0.url.absoluteString == "https://example.com/history" }))
    }

    @Test func parsesNetscapeHTMLBookmarks() throws {
        let html = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p>
            <DT><A HREF="https://example.com/one">One &amp; Two</A>
            <DT><A HREF="javascript:void(0)">Bookmarklet</A>
            <DT><A HREF="https://example.com/two">Second</A>
        </DL><p>
        """
        let data = try #require(html.data(using: .utf8))
        let items = BrowserImporterService.shared.parseHTMLBookmarks(data: data)

        #expect(items.count == 2)
        #expect(items[0].title == "One & Two")
        #expect(items[1].url.absoluteString == "https://example.com/two")
    }

    @MainActor
    @Test func appliesAllDestinationModesAndDeduplicatesURLs() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: TabContainer.self, History.self, Download.self, configurations: config)
        let context = ModelContext(container)

        let existingSpace = TabContainer(name: "Work", emoji: "💼")
        context.insert(existingSpace)
        let existingTab = Tab(
            url: URL(string: "https://apple.com")!,
            title: "Apple",
            container: existingSpace,
            type: .pinned,
            order: 0,
            isPrivate: false
        )
        context.insert(existingTab)
        existingSpace.tabs.append(existingTab)
        try context.save()

        let chromePayload = BrowserImportPayload(
            source: .chrome,
            spaces: [
                ImportedSpaceBundle(
                    name: "Chrome",
                    emoji: "🌐",
                    items: [
                        ImportedBookmarkItem(title: "Apple", url: URL(string: "https://apple.com")!, isFavorite: true),
                        ImportedBookmarkItem(title: "Swift", url: URL(string: "https://swift.org")!, isFavorite: false)
                    ]
                )
            ]
        )
        let firefoxPayload = BrowserImportPayload(
            source: .firefox,
            spaces: [
                ImportedSpaceBundle(
                    name: "Firefox",
                    emoji: "🦊",
                    items: [
                        ImportedBookmarkItem(title: "Swift Dup", url: URL(string: "https://swift.org")!, isFavorite: false),
                        ImportedBookmarkItem(title: "Mozilla", url: URL(string: "https://mozilla.org")!, isFavorite: true)
                    ]
                )
            ]
        )

        // 1. Merge into existing space (skips apple.com and duplicate swift.org)
        let existingSummary = try await BrowserImporterService.shared.applyImport(
            payloads: [chromePayload, firefoxPayload],
            destination: .existingSpace(containerID: existingSpace.id),
            in: context
        )
        #expect(existingSummary.createdSpacesCount == 0)
        #expect(existingSummary.importedItemsCount == 2)
        #expect(existingSummary.skippedDuplicatesCount == 2)
        #expect(existingSpace.tabs.count == 3)

        // 2. Combine into one new Space
        let mergedSummary = try await BrowserImporterService.shared.applyImport(
            payloads: [chromePayload, firefoxPayload],
            destination: .mergedNewSpace(name: "All Browsers", emoji: "📦"),
            in: context
        )
        #expect(mergedSummary.createdSpacesCount == 1)
        #expect(mergedSummary.importedItemsCount == 3)
        #expect(mergedSummary.skippedDuplicatesCount == 1)

        // 3. Separate spaces
        let separateSummary = try await BrowserImporterService.shared.applyImport(
            payloads: [chromePayload, firefoxPayload],
            destination: .separateSpaces,
            in: context
        )
        #expect(separateSummary.createdSpacesCount == 2)
        #expect(separateSummary.importedItemsCount == 4)
    }
}
