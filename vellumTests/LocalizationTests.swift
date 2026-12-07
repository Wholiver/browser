import Foundation
@testable import Vellum
import Testing

struct LocalizationTests {
    @Test func resolvesEnglishAndSimplifiedChineseStrings() {
        let en = Locale(identifier: "en")
        let zhHans = Locale(identifier: "zh-Hans")

        #expect(L10n.string("General", locale: en) == "General")
        #expect(L10n.string("Follow System", locale: en) == "Follow System")
        #expect(L10n.format("Search on %@", locale: en, "Google") == "Search on Google")

        #expect(L10n.string("General", locale: zhHans) == "通用")
        #expect(L10n.string("Follow System", locale: zhHans) == "跟随系统")
        #expect(L10n.format("Search on %@", locale: zhHans, "Google") == "在 Google 上搜索")
    }
}
