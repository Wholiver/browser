import Combine
import Foundation
import SwiftUI

struct EmojiCategory: Identifiable {
    let id = UUID()
    let category: String
    let emojis: [EmojiItem]
}

struct EmojiItem: Codable, Identifiable {
    var id = UUID()
    let emoji: String
    let name: String
    let searchName: String
    let code: [String]?

    init(id: UUID = UUID(), emoji: String, name: String, code: [String]? = nil) {
        self.id = id
        self.emoji = emoji
        self.name = name
        self.searchName = name.lowercased()
        self.code = code
    }
}

private enum EmojiDataCache {
    static let lock = NSLock()
    static var cachedCategories: [EmojiCategory]?
    static var cachedAllEmojis: [EmojiItem]?
}

class EmojiViewModel: ObservableObject {
    @Published var categories: [EmojiCategory] = []
    @Published var searchText: String = ""
    @Published var selectedCategory: String?
    @Published var isLoading: Bool = true
    @Published var error: String?

    private var allEmojis: [EmojiItem] = []

    init() {
        loadEmojis()
    }

    private func loadEmojis() {
        EmojiDataCache.lock.lock()
        if let cached = EmojiDataCache.cachedCategories,
           let cachedAll = EmojiDataCache.cachedAllEmojis
        {
            EmojiDataCache.lock.unlock()
            self.categories = cached
            self.allEmojis = cachedAll
            self.selectedCategory = cached.first?.category
            self.isLoading = false
            return
        }
        EmojiDataCache.lock.unlock()

        guard let url = Bundle.main.url(forResource: "emoji-set", withExtension: "json") else {
            error = "JSON file not found."
            isLoading = false
            return
        }

        Task.detached(priority: .userInitiated) {
            do {
                let data = try Data(contentsOf: url)
                let parsed = try Self.parseEmojiData(data)
                let flattened = parsed.flatMap(\.emojis)

                EmojiDataCache.lock.lock()
                EmojiDataCache.cachedCategories = parsed
                EmojiDataCache.cachedAllEmojis = flattened
                EmojiDataCache.lock.unlock()

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.categories = parsed
                    self.allEmojis = flattened
                    self.selectedCategory = parsed.first?.category
                    self.isLoading = false
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.error = error.localizedDescription
                    self?.isLoading = false
                }
            }
        }
    }

    static func parseEmojiData(_ data: Data) throws -> [EmojiCategory] {
        let json = try JSONSerialization.jsonObject(with: data)

        // Compact format: [["CategoryName", [["😀", "grinning face"], ...]], ...]
        if let compactCategories = json as? [[Any]] {
            return compactCategories.compactMap { entry in
                guard entry.count == 2,
                      let category = entry[0] as? String,
                      let rawItems = entry[1] as? [[String]]
                else {
                    return nil
                }
                let emojis = rawItems.compactMap { pair -> EmojiItem? in
                    guard pair.count >= 2 else { return nil }
                    return EmojiItem(emoji: pair[0], name: pair[1])
                }
                return EmojiCategory(category: category, emojis: emojis)
            }
        }

        // Legacy nested dictionary format
        guard let root = json as? [String: Any],
              let emojisDict = root["emojis"] as? [String: Any]
        else {
            throw NSError(domain: "Invalid JSON structure", code: 0)
        }

        let categoryOrder = [
            "Smileys, Emotion, People & Body",
            "Animals & Nature",
            "Food & Drink",
            "Travel, Places & Activities",
            "Objects",
            "Symbols",
            "Flags"
        ]

        var result: [EmojiCategory] = []

        for category in categoryOrder {
            guard let subcategories = emojisDict[category] as? [String: Any] else { continue }
            let subcategoryOrder = Self.getSubcategoryOrder(for: category)

            let emojis: [EmojiItem] =
                subcategoryOrder.isEmpty
                    ? Self.extractEmojis(from: subcategories)
                    : subcategoryOrder.flatMap { subcat -> [EmojiItem] in
                        guard let items = subcategories[subcat] as? [[String: Any]] else { return [] }
                        return items.compactMap(EmojiItem.init(from:))
                    }

            result.append(EmojiCategory(category: category, emojis: emojis))
        }

        return result
    }

    private static func extractEmojis(from subcategories: [String: Any]) -> [EmojiItem] {
        subcategories.values.compactMap { $0 as? [[String: Any]] }
            .flatMap { $0.compactMap(EmojiItem.init(from:)) }
    }

    private static func getSubcategoryOrder(for category: String) -> [String] {
        switch category {
        case "Smileys, Emotion, People & Body":
            return [
                "face-smiling", "face-affection", "face-tongue", "face-hand",
                "face-neutral-skeptical", "face-sleepy", "face-unwell",
                "face-hat", "face-glasses", "face-concerned", "face-negative",
                "face-costume", "cat-face", "monkey-face", "emotion",
                "hand-fingers-open", "hand-fingers-partial", "hand-single-finger",
                "hand-fingers-closed", "hands", "hand-prop", "body-parts",
                "person", "person-gesture", "person-role", "person-fantasy",
                "person-activity", "person-sport", "person-resting",
                "family", "person-symbol"
            ]
        case "Animals & Nature":
            return [
                "animal-mammal", "animal-bird", "animal-amphibian", "animal-reptile",
                "animal-marine", "animal-bug", "plant-flower", "plant-other"
            ]
        case "Food & Drink":
            return [
                "food-fruit", "food-vegetable", "food-prepared", "food-asian",
                "food-marine", "food-sweet", "drink"
            ]
        default:
            return []
        }
    }

    var filteredEmojis: [EmojiItem] {
        guard !searchText.isEmpty else {
            return
                selectedCategory
                    .flatMap { category in categories.first(where: { $0.category == category })?.emojis }
                    ?? []
        }

        let query = searchText.lowercased()
        return allEmojis.filter { $0.searchName.contains(query) }
    }
}

private extension EmojiItem {
    init?(from dict: [String: Any]) {
        guard let emoji = dict["emoji"] as? String,
              let name = dict["name"] as? String
        else {
            return nil
        }
        let code = dict["code"] as? [String]
        self.init(emoji: emoji, name: name, code: code)
    }
}
