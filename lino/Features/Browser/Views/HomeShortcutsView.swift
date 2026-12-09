import SwiftUI

struct HomeShortcutItem: Identifiable, Equatable, Codable {
    let id: UUID
    var title: String
    var urlString: String

    init(id: UUID = UUID(), title: String, urlString: String) {
        self.id = id
        self.title = title
        self.urlString = urlString
    }

    var url: URL? {
        URL(string: urlString)
    }

    var host: String? {
        url?.host
    }
}

@MainActor
final class HomeShortcutsStore: ObservableObject {
    static let shared = HomeShortcutsStore()

    private static let storageKey = "lino.homeShortcuts"

    @Published private(set) var items: [HomeShortcutItem] = []

    private init() {
        load()
    }

    func addShortcut(title: String, rawURL: String) {
        guard let normalizedURL = Self.normalizeURLString(rawURL) else { return }
        let resolvedTitle = Self.resolveTitle(title: title, urlString: normalizedURL)
        items.append(HomeShortcutItem(title: resolvedTitle, urlString: normalizedURL))
        save()
    }

    func removeShortcut(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    nonisolated static func normalizeURLString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host,
              !host.isEmpty
        else {
            return nil
        }
        return url.absoluteString
    }

    nonisolated static func resolveTitle(title: String, urlString: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if let host = URL(string: urlString)?.host {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return urlString
    }

    private func load() {
        let defaults = UserDefaults.standard
        let legacyKeys = ["llino.homeShortcuts", "vellum.homeShortcuts"]
        let data = defaults.data(forKey: Self.storageKey)
            ?? legacyKeys.lazy.compactMap { defaults.data(forKey: $0) }.first
        if let data,
           let decoded = try? JSONDecoder().decode([HomeShortcutItem].self, from: data)
        {
            items = decoded
            if defaults.data(forKey: Self.storageKey) == nil {
                save()
                for key in legacyKeys {
                    defaults.removeObject(forKey: key)
                }
            }
        } else {
            items = []
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

struct HomeShortcutsView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var historyManager: HistoryManager
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var privacyMode: PrivacyMode

    @StateObject private var store = HomeShortcutsStore.shared
    @State private var showingAddPopover = false
    @State private var newTitle = ""
    @State private var newURL = ""

    private let columnsPerRow = 5

    private var canSubmitNewShortcut: Bool {
        HomeShortcutsStore.normalizeURLString(newURL) != nil
    }

    private enum GridEntry: Identifiable {
        case shortcut(HomeShortcutItem)
        case add

        var id: String {
            switch self {
            case .shortcut(let item): item.id.uuidString
            case .add: "add-shortcut"
            }
        }
    }

    private var chunkedRows: [[GridEntry]] {
        let entries = store.items.map { GridEntry.shortcut($0) } + [.add]
        return stride(from: 0, to: entries.count, by: columnsPerRow).map { start in
            Array(entries[start ..< min(start + columnsPerRow, entries.count)])
        }
    }

    var body: some View {
        VStack(alignment: .center, spacing: 10) {
            ForEach(Array(chunkedRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 10) {
                    ForEach(row) { entry in
                        switch entry {
                        case .shortcut(let item):
                            HomeShortcutTile(
                                item: item,
                                onOpen: { openShortcut(item) },
                                onRemove: { store.removeShortcut(id: item.id) }
                            )
                        case .add:
                            AddShortcutTile {
                                showingAddPopover.toggle()
                            }
                            .popover(isPresented: $showingAddPopover, arrowEdge: .bottom) {
                                addShortcutPopover
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 20)
    }

    private var addShortcutPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Shortcut")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.foreground)

            LinoInput(
                text: $newTitle,
                placeholder: "Name (optional)",
                size: .sm
            )

            LinoInput(
                text: $newURL,
                placeholder: "https://example.com",
                size: .sm,
                onSubmit: submitNewShortcut
            )

            HStack {
                Spacer()
                LinoButton(
                    label: "Cancel",
                    variant: .secondary,
                    size: .sm,
                    action: {
                        resetPopoverFields()
                        showingAddPopover = false
                    }
                )
                LinoButton(
                    label: "Add",
                    size: .sm,
                    isDisabled: !canSubmitNewShortcut,
                    action: submitNewShortcut
                )
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    private func submitNewShortcut() {
        guard canSubmitNewShortcut else { return }
        store.addShortcut(title: newTitle, rawURL: newURL)
        resetPopoverFields()
        showingAddPopover = false
    }

    private func resetPopoverFields() {
        newTitle = ""
        newURL = ""
    }

    private func openShortcut(_ item: HomeShortcutItem) {
        guard let url = item.url else { return }
        tabManager.openTab(
            url: url,
            historyManager: historyManager,
            downloadManager: downloadManager,
            isPrivate: privacyMode.isPrivate
        )
    }
}

private struct AddShortcutTile: View {
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    ConditionallyConcentricRectangle(cornerRadius: 14, style: .continuous)
                        .fill(theme.foreground.opacity(isHovered ? 0.08 : 0.045))
                        .frame(width: 48, height: 48)

                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(theme.foreground.opacity(isHovered ? 0.85 : 0.55))
                }

                Text("Add Shortcut")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.foreground.opacity(isHovered ? 0.85 : 0.6))
                    .lineLimit(1)
            }
            .frame(width: 96, height: 96)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 14, style: .continuous)
                    .fill(theme.foreground.opacity(isHovered ? 0.045 : 0))
            )
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct HomeShortcutTile: View {
    let item: HomeShortcutItem
    let onOpen: () -> Void
    let onRemove: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 8) {
                ZStack {
                    ConditionallyConcentricRectangle(cornerRadius: 14, style: .continuous)
                        .fill(theme.foreground.opacity(isHovered ? 0.08 : 0.045))
                        .frame(width: 48, height: 48)

                    if let host = item.host {
                        FavIcon(
                            isWebViewReady: true,
                            favicon: FaviconService.shared.faviconURL(for: host),
                            faviconLocalFile: nil,
                            textColor: theme.foreground.opacity(0.7)
                        )
                        .scaleEffect(1.35)
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(theme.foreground.opacity(0.7))
                    }
                }

                Text(item.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.foreground.opacity(isHovered ? 0.9 : 0.7))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 6)
            }
            .frame(width: 96, height: 96)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 14, style: .continuous)
                    .fill(theme.foreground.opacity(isHovered ? 0.05 : 0))
            )
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: 14))
            .onTapGesture {
                onOpen()
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.foreground.opacity(0.65))
                    .frame(width: 18, height: 18)
                    .background(theme.background.opacity(0.85))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(6)
            .help("Remove Shortcut")
            .opacity(isHovered ? 1 : 0)
            .allowsHitTesting(isHovered)
        }
        .contextMenu {
            Button("Remove Shortcut", role: .destructive, action: onRemove)
        }
        .onHover { isHovered = $0 }
    }
}
