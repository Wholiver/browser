import Foundation

/// Native Chromium/CEF find-in-page controller backed by `CefBrowserHost::Find` and `CefFindHandler`.
/// Never mutates page DOM, supports iframes / Shadow DOM / PDFs, and reports exact match ordinals.
final class FindController: NSObject {
    let page: BrowserPage
    private var lastQuery: String = ""
    private var onMatchUpdate: ((Int, Int) -> Void)?

    init(page: BrowserPage) {
        self.page = page
        super.init()
    }

    func setMatchUpdateHandler(_ handler: @escaping (Int, Int) -> Void) {
        onMatchUpdate = handler
        page.onFindResult = { [weak self] count, activeOrdinal, _ in
            guard let self else { return }
            let clampedCurrent = count > 0 ? max(1, activeOrdinal) : 0
            self.onMatchUpdate?(clampedCurrent, count)
        }
    }

    func highlight(_ searchTerm: String) {
        lastQuery = searchTerm
        guard !searchTerm.isEmpty else {
            clearMatches()
            return
        }
        page.find(text: searchTerm, forward: true, matchCase: false, findNext: false)
    }

    func nextMatch() {
        guard !lastQuery.isEmpty else { return }
        page.find(text: lastQuery, forward: true, matchCase: false, findNext: true)
    }

    func previousMatch() {
        guard !lastQuery.isEmpty else { return }
        page.find(text: lastQuery, forward: false, matchCase: false, findNext: true)
    }

    func clearMatches() {
        lastQuery = ""
        page.stopFinding(clearSelection: true)
        onMatchUpdate?(0, 0)
    }

    func detach() {
        page.stopFinding(clearSelection: true)
        page.onFindResult = nil
        onMatchUpdate = nil
    }
}
