import AppKit
import Foundation
import SwiftUI

enum ImportBrowserSource: String, CaseIterable, Identifiable, Hashable {
    case arc
    case chrome
    case safari
    case firefox

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .arc: return "Arc"
        case .chrome: return "Google Chrome"
        case .safari: return "Safari"
        case .firefox: return "Firefox"
        }
    }

    var shortName: String {
        switch self {
        case .arc: return "Arc"
        case .chrome: return "Chrome"
        case .safari: return "Safari"
        case .firefox: return "Firefox"
        }
    }

    var defaultSpaceName: String {
        shortName
    }

    var defaultEmoji: String {
        switch self {
        case .arc: return "🌈"
        case .chrome: return "🌐"
        case .safari: return "🧭"
        case .firefox: return "🦊"
        }
    }

    var symbolName: String {
        switch self {
        case .arc: return "circle.hexagonalpath.fill"
        case .chrome: return "globe"
        case .safari: return "safari"
        case .firefox: return "flame.fill"
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .arc: return "company.thebrowser.Browser"
        case .chrome: return "com.google.Chrome"
        case .safari: return "com.apple.Safari"
        case .firefox: return "org.mozilla.firefox"
        }
    }

    var fallbackAppPaths: [String] {
        switch self {
        case .arc:
            return ["/Applications/Arc.app"]
        case .chrome:
            return ["/Applications/Google Chrome.app"]
        case .safari:
            return [
                "/Applications/Safari.app",
                "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
                "/System/Cryptexes/App/System/Applications/Safari.app"
            ]
        case .firefox:
            return ["/Applications/Firefox.app"]
        }
    }

    var tintColor: Color {
        switch self {
        case .arc: return Color(hex: "#F26B6B")
        case .chrome: return Color(hex: "#4285F4")
        case .safari: return Color(hex: "#0A84FF")
        case .firefox: return Color(hex: "#FF7139")
        }
    }

    /// Real Finder/Dock icon for the installed browser, when available.
    var appIcon: NSImage? {
        if let cached = Self.iconCache[self] {
            return cached.isEmpty ? nil : cached.image
        }

        let workspace = NSWorkspace.shared
        var icon: NSImage?
        if let appURL = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            icon = workspace.icon(forFile: appURL.path)
        }
        if icon == nil {
            for path in fallbackAppPaths where FileManager.default.fileExists(atPath: path) {
                icon = workspace.icon(forFile: path)
                break
            }
        }

        if let icon {
            icon.size = NSSize(width: 64, height: 64)
            Self.iconCache[self] = CachedIcon(image: icon, isEmpty: false)
            return icon
        }

        Self.iconCache[self] = CachedIcon(image: NSImage(), isEmpty: true)
        return nil
    }

    private struct CachedIcon {
        let image: NSImage
        let isEmpty: Bool
    }

    private static var iconCache: [ImportBrowserSource: CachedIcon] = [:]
}

struct BrowserSourceIcon: View {
    let source: ImportBrowserSource
    var size: CGFloat = 14
    var fallbackForeground: Color = .secondary

    var body: some View {
        Group {
            if let icon = source.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: source.symbolName)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(fallbackForeground)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: max(3, size * 0.22), style: .continuous))
        .accessibilityHidden(true)
    }
}

enum BrowserDetectionStatus: Equatable {
    case available(bookmarks: Int, history: Int, spaceCount: Int?)
    case needsPermission
    case notInstalled
    case empty

    var isImportable: Bool {
        switch self {
        case .available(let bookmarks, let history, _):
            return bookmarks > 0 || history > 0
        case .needsPermission:
            return true
        case .notInstalled, .empty:
            return false
        }
    }

    var totalCount: Int {
        switch self {
        case .available(let bookmarks, let history, _):
            return bookmarks + history
        default:
            return 0
        }
    }
}

struct ImportedBookmarkItem: Equatable, Hashable {
    let title: String
    let url: URL
    let isFavorite: Bool
}

struct ImportedHistoryItem: Equatable, Hashable {
    let title: String
    let url: URL
    let visitCount: Int
    let lastAccessedAt: Date
}

struct ImportedSpaceBundle: Equatable {
    let name: String
    let emoji: String
    let items: [ImportedBookmarkItem]
}

struct BrowserImportPayload: Equatable {
    let source: ImportBrowserSource
    let spaces: [ImportedSpaceBundle]
    let history: [ImportedHistoryItem]

    init(
        source: ImportBrowserSource,
        spaces: [ImportedSpaceBundle],
        history: [ImportedHistoryItem] = []
    ) {
        self.source = source
        self.spaces = spaces
        self.history = history
    }

    var bookmarkCount: Int {
        spaces.reduce(0) { $0 + $1.items.count }
    }

    var historyCount: Int {
        history.count
    }

    var totalItemCount: Int {
        bookmarkCount + historyCount
    }
}

enum ImportDestinationMode: Equatable, Hashable {
    case separateSpaces
    case mergedNewSpace(name: String, emoji: String)
    case existingSpace(containerID: UUID)
}

struct BrowserImportSummary: Equatable {
    let createdSpacesCount: Int
    let importedItemsCount: Int
    let importedHistoryCount: Int
    let skippedDuplicatesCount: Int
    let primaryTargetContainerID: UUID?

    var totalImportedCount: Int {
        importedItemsCount + importedHistoryCount
    }
}

enum BrowserImporterError: LocalizedError {
    case fileNotFound(String)
    case permissionDenied(String)
    case invalidFormat(String)
    case sqliteFailure(String)
    case destinationSpaceMissing

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "Could not find browser data at \(path)."
        case .permissionDenied(let path):
            return "Permission required to read \(path)."
        case .invalidFormat(let message):
            return "Invalid browser data: \(message)"
        case .sqliteFailure(let message):
            return "Database read failed: \(message)"
        case .destinationSpaceMissing:
            return "The selected destination Space no longer exists."
        }
    }
}
