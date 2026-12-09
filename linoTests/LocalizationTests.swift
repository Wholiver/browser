import Foundation
@testable import Lino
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

        #expect(L10n.string("Welcome to Lino", locale: en) == "Welcome to Lino")
        #expect(L10n.string("Welcome to Lino", locale: zhHans) == "欢迎使用 Lino")
        #expect(L10n.string("Start Browsing", locale: zhHans) == "开始浏览")
        #expect(L10n.string("New Space per browser", locale: zhHans) == "各自新建 Space")
    }
}
