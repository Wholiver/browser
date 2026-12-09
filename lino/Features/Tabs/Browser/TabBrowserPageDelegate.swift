import AppKit
import SwiftUI

final class TabBrowserPageDelegate: BrowserPageDelegate {
    weak var tab: Tab?
    weak var mediaController: MediaController?
    weak var passwordCoordinator: PasswordAutofillCoordinator?

    private var historyUpdateWorkItem: DispatchWorkItem?
    private var lastRecordedHistoryKey: String?

    func browserPage(
        _ page: BrowserPage,
        decidePolicyFor navigationAction: BrowserNavigationAction
    ) -> BrowserNavigationActionDisposition {
        guard navigationAction.modifierFlags.contains(.command),
              navigationAction.request.url != nil
        else {
            return .allow
        }

        return .openInNewTab
    }

    func browserPage(_ page: BrowserPage, didRequestOpenInNewTab url: URL) {
        guard let tab,
              let tabManager = tab.tabManager,
              let historyManager = tab.historyManager
        else {
            return
        }

        MainActor.assumeIsolated {
            _ = tabManager.openTab(
                url: url,
                historyManager: historyManager,
                downloadManager: tab.downloadManager,
                isPrivate: tab.isPrivate
            )
        }
    }

    func browserPage(
        _ page: BrowserPage,
        didCreatePopupPage popupPage: BrowserPage,
        for navigationAction: BrowserNavigationAction
    ) -> Bool {
        guard let tab, let tabManager = tab.tabManager else {
            return false
        }

        return MainActor.assumeIsolated {
            let shouldFocus = tabManager.activeTab == nil || tabManager.activeTab?.id == tab.id
            _ = tabManager.openPopupTab(
                in: tab.container,
                url: navigationAction.request.url,
                page: popupPage,
                historyManager: tab.historyManager,
                downloadManager: tab.downloadManager,
                focusAfterOpening: shouldFocus,
                isPrivate: tab.isPrivate
            )
            return true
        }
    }

    func browserPage(_ page: BrowserPage, didUpdateNavigation event: BrowserNavigationEvent) {
        guard let tab else { return }

        switch event.phase {
        case .started:
            tab.clearNavigationError()
            tab.maintainSnapShots()
            passwordCoordinator?.handleNavigationStarted(to: event.url)
            if tab.isLoading != event.isLoading {
                tab.isLoading = event.isLoading
            }
            tab.loadingProgress = event.progress
            tab.navigationState.update(
                isLoading: event.isLoading,
                canGoBack: page.canGoBack,
                canGoForward: page.canGoForward
            )
            if let url = event.url {
                tab.updateURL(url)
            }

        case .committed:
            if tab.isLoading != event.isLoading {
                tab.isLoading = event.isLoading
            }
            tab.loadingProgress = event.progress
            tab.navigationState.update(
                isLoading: event.isLoading,
                canGoBack: page.canGoBack,
                canGoForward: page.canGoForward
            )
            if let url = event.url {
                tab.updateURL(url)
                tab.applySavedZoomForCurrentURL()
                tab.setFavicon()
            }
            if let title = event.title, !title.isEmpty, tab.title != title {
                tab.title = title
                MainActor.assumeIsolated {
                    mediaController?.syncTitleForTab(tab.id, newTitle: title)
                }
            }

        case .stateUpdated:
            if tab.isLoading != event.isLoading {
                tab.isLoading = event.isLoading
            }
            tab.navigationState.update(
                isLoading: event.isLoading,
                canGoBack: page.canGoBack,
                canGoForward: page.canGoForward
            )

        case .titleUpdated:
            if let title = event.title, !title.isEmpty, tab.title != title {
                tab.title = title
                MainActor.assumeIsolated {
                    mediaController?.syncTitleForTab(tab.id, newTitle: title)
                }
            }

        case .finished:
            if tab.isLoading != event.isLoading {
                tab.isLoading = event.isLoading
            }
            tab.loadingProgress = event.progress
            tab.navigationState.update(
                isLoading: event.isLoading,
                canGoBack: page.canGoBack,
                canGoForward: page.canGoForward
            )
            if let title = event.title, !title.isEmpty, tab.title != title {
                tab.title = title
                MainActor.assumeIsolated {
                    mediaController?.syncTitleForTab(tab.id, newTitle: title)
                }
            }
            if let url = event.url {
                tab.updateURL(url)
                tab.setFavicon()
                tab.updateHistory()
                tab.updateHeaderColor()
            }
            // Resync sidebar mouse shield after history/bfcache restores so a
            // leftover `lino-sb-shield` cannot keep eating dragenter.
            NotificationCenter.default.post(name: .tabDidFinishNavigation, object: tab)
        }
    }

    func browserPage(_ page: BrowserPage, didFailNavigationWith error: Error, failingURL: URL?) {
        tab?.setNavigationError(error, for: failingURL)
    }

    func browserPage(_ page: BrowserPage, didReceiveScriptMessage message: BrowserScriptMessage) {
        guard let tab else { return }

        switch message.name {
        case "listener":
            handleURLUpdateMessage(message.body, for: tab)
        case "linkHover":
            let hovered = (message.body as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nextHovered = hovered.isEmpty ? nil : hovered
            if tab.hoveredLinkURL != nextHovered {
                tab.hoveredLinkURL = nextHovered
            }
        case "mediaEvent":
            handleMediaEventMessage(message.body, for: tab)
        case "themeColor":
            handleThemeColorMessage(message.body, for: tab)
        default:
            break
        }
    }

    func browserPage(
        _ page: BrowserPage,
        didReceiveAutofillMessage name: String,
        body: Any,
        frameURL: URL?,
        isMainFrame: Bool,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard let passwordCoordinator else {
            replyHandler("{}", nil)
            return
        }
        passwordCoordinator.handleAutofillMessage(
            name: name,
            body: body,
            frameURL: frameURL ?? page.currentURL,
            pageURL: page.currentURL,
            isMainFrame: isMainFrame,
            replyHandler: replyHandler
        )
    }

    private func handleThemeColorMessage(_ body: Any, for tab: Tab) {
        guard !tab.colorUpdated else { return }
        var parsedColor: NSColor?
        if let dict = body as? [String: Any],
           let r = (dict["r"] as? NSNumber)?.doubleValue,
           let g = (dict["g"] as? NSNumber)?.doubleValue,
           let b = (dict["b"] as? NSNumber)?.doubleValue
        {
            parsedColor = NSColor(
                calibratedRed: CGFloat(min(max(r, 0), 255) / 255.0),
                green: CGFloat(min(max(g, 0), 255) / 255.0),
                blue: CGFloat(min(max(b, 0), 255) / 255.0),
                alpha: 1.0
            )
        } else if let cssColor = body as? String {
            parsedColor = Self.parseCSSColor(cssColor)
        }
        if let parsedColor {
            DispatchQueue.main.async {
                tab.updateBackgroundColor(Color(nsColor: parsedColor))
                tab.colorUpdated = true
            }
        }
    }

    func browserPage(
        _ page: BrowserPage,
        requestPermission permission: BrowserPermissionKind,
        origin: URL?,
        decisionHandler: @escaping (BrowserPermissionDecision) -> Void
    ) {
        let host = (origin?.host ?? page.currentURL?.host ?? "").lowercased()
        let settings = SettingsStore.shared

        if !host.isEmpty, let existing = settings.sitePermissions[host] {
            let allowed = existing.camera || existing.microphone
            decisionHandler(allowed ? .grant : .deny)
            return
        }

        let displayHost = host.isEmpty ? L10n.string("This website") : host
        let alert = NSAlert()
        alert.messageText = L10n.format("Allow %@ to use your camera and microphone?", displayHost)
        alert.informativeText = L10n.string("You can change site permissions anytime in Settings.")
        alert.alertStyle = .informational
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = L10n.string("Remember this decision for this site")
        alert.suppressionButton?.state = .on
        alert.addButton(withTitle: L10n.string("Allow"))
        alert.addButton(withTitle: L10n.string("Deny"))

        let granted = alert.runModal() == .alertFirstButtonReturn
        if !host.isEmpty, alert.suppressionButton?.state == .on {
            var entry = settings.sitePermissions[host] ?? SitePermissionSettings(
                host: host,
                camera: false,
                microphone: false,
                location: false,
                notifications: false
            )
            entry.camera = granted
            entry.microphone = granted
            settings.upsertSitePermission(entry)
        }
        decisionHandler(granted ? .grant : .deny)
    }

    func browserPage(
        _ page: BrowserPage,
        runOpenPanelWith options: BrowserOpenPanelOptions,
        completion: @escaping ([URL]?) -> Void
    ) {
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = options.allowsDirectories
        openPanel.allowsMultipleSelection = options.allowsMultipleSelection
        openPanel.begin { result in
            completion(result == .OK ? openPanel.urls : nil)
        }
    }

    func browserPage(_ page: BrowserPage, runJavaScriptAlert message: String) {
        let alert = NSAlert()
        alert.messageText = L10n.string("Alert")
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("OK"))
        alert.runModal()
    }

    func browserPage(_ page: BrowserPage, runJavaScriptConfirm message: String, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = L10n.string("Confirm")
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("OK"))
        alert.addButton(withTitle: L10n.string("Cancel"))
        completion(alert.runModal() == .alertFirstButtonReturn)
    }

    func browserPage(
        _ page: BrowserPage,
        runJavaScriptPrompt prompt: String,
        defaultText: String?,
        completion: @escaping (String?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = L10n.string("Prompt")
        alert.informativeText = prompt
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("OK"))
        alert.addButton(withTitle: L10n.string("Cancel"))

        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        textField.stringValue = defaultText ?? ""
        alert.accessoryView = textField
        alert.window.initialFirstResponder = textField

        if alert.runModal() == .alertFirstButtonReturn {
            completion(textField.stringValue)
        } else {
            completion(nil)
        }
    }

    func browserPageDidRequestClose(_ page: BrowserPage) {
        MainActor.assumeIsolated {
            guard let tab, let tabManager = tab.tabManager else { return }
            tabManager.closeTab(tab: tab, shouldTrackForRestore: false)
        }
    }

    func browserPageDidRequestActivate(_ page: BrowserPage) {
        MainActor.assumeIsolated {
            guard let tab, let tabManager = tab.tabManager else { return }
            if tabManager.activeTab?.id != tab.id {
                tabManager.activateTab(tab)
            }
            tab.pageWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func browserPage(
        _ page: BrowserPage,
        requestHTTPAuthenticationFor challenge: BrowserHTTPAuthenticationChallenge,
        completion: @escaping ((username: String, password: String)?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = L10n.string("Authentication Required")
        let target = challenge.port > 0 && challenge.port != 80 && challenge.port != 443
            ? "\(challenge.host):\(challenge.port)"
            : challenge.host
        if let realm = challenge.realm, !realm.isEmpty {
            alert.informativeText = "\(target) — \(realm)"
        } else {
            alert.informativeText = target
        }
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("Sign In"))
        alert.addButton(withTitle: L10n.string("Cancel"))

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 56))
        let usernameField = NSTextField(frame: NSRect(x: 0, y: 32, width: 300, height: 24))
        usernameField.placeholderString = L10n.string("Username")
        let passwordField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        passwordField.placeholderString = L10n.string("Password")
        container.addSubview(usernameField)
        container.addSubview(passwordField)
        alert.accessoryView = container
        alert.window.initialFirstResponder = usernameField

        if alert.runModal() == .alertFirstButtonReturn {
            completion((username: usernameField.stringValue, password: passwordField.stringValue))
        } else {
            completion(nil)
        }
    }

    func browserPage(_ page: BrowserPage, didStartDownload download: BrowserDownloadTask) {
        MainActor.assumeIsolated {
            let downloadManager = tab?.downloadManager ?? tab?.tabManager?.defaultDownloadManager
            downloadManager?.handleDownload(download)

            guard page.isDownloadNavigation, let tab else { return }

            if let committedURL = page.lastCommittedURL {
                tab.updateURL(committedURL)
            } else if let tabManager = tab.tabManager {
                tabManager.closeTab(tab: tab)
            }
        }
    }

    func takeSnapshotAfterLoad(_ page: BrowserPage) {
        guard let tab, tab.maybeIsActive, !tab.colorUpdated else { return }
        guard !page.isLoading, page.contentView.bounds.width > 0 else { return }

        // Zero-CDP native IPC path: fire-and-forget CefFrame::ExecuteJavaScript posts theme color
        // back via window.__linoNativePost without ever attaching DevTools (Runtime.enable/Page.enable)
        // to normal browsing tabs or triggering mid-session anti-bot checks on OAuth/login pages.
        let postColorJS = """
        (function(){
            try {
                if (typeof window.__linoPostThemeColor === 'function') {
                    window.__linoPostThemeColor();
                } else if (typeof window.__linoExtractThemeColor === 'function' && window.__linoBridge) {
                    var c = window.__linoExtractThemeColor();
                    if (c) window.__linoBridge.postMessage('themeColor', c);
                }
            } catch (_) {}
        })();
        """
        page.evaluateJavaScript(postColorJS, completion: nil)
    }

    private static func parseCSSColor(_ raw: String) -> NSColor? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            let hex = String(trimmed.dropFirst())
            if hex.count == 3 {
                let expanded = hex.map { "\($0)\($0)" }.joined()
                return NSColor(hex: expanded)
            }
            if hex.count == 6 || hex.count == 8 {
                return NSColor(hex: hex)
            }
        }
        if trimmed.lowercased().hasPrefix("rgb") {
            guard let open = trimmed.firstIndex(of: "("),
                  let close = trimmed.lastIndex(of: ")")
            else { return nil }
            let parts = trimmed[trimmed.index(after: open)..<close]
                .split(whereSeparator: { $0 == "," || $0 == "/" || $0 == " " })
                .compactMap { Double($0) }
            guard parts.count >= 3 else { return nil }
            let alpha = parts.count >= 4 ? parts[3] : 1.0
            guard alpha >= 0.1 else { return nil }
            return NSColor(
                calibratedRed: CGFloat(min(max(parts[0], 0), 255) / 255.0),
                green: CGFloat(min(max(parts[1], 0), 255) / 255.0),
                blue: CGFloat(min(max(parts[2], 0), 255) / 255.0),
                alpha: 1.0
            )
        }
        return nil
    }

    private func handleURLUpdateMessage(_ body: Any?, for tab: Tab) {
        let update: URLUpdate
        if let dict = body as? [String: Any],
           let href = dict["href"] as? String,
           let title = dict["title"] as? String
        {
            update = URLUpdate(href: href, title: title, favicon: dict["favicon"] as? String)
        } else if let jsonString = body as? String,
                  let jsonData = jsonString.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(URLUpdate.self, from: jsonData)
        {
            update = decoded
        } else {
            return
        }

        let oldTitle = tab.title
        if oldTitle != update.title {
            tab.title = update.title
        }
        if let updatedURL = URL(string: update.href) {
            tab.updateURL(updatedURL)
        }
        let preferredFaviconURL = update.favicon.flatMap(URL.init(string:))
        tab.setFavicon(preferredURL: preferredFaviconURL)

        scheduleHistoryUpdate(for: tab)

        if oldTitle != update.title, !update.title.isEmpty {
            MainActor.assumeIsolated {
                mediaController?.syncTitleForTab(tab.id, newTitle: update.title)
            }
        }
    }

    private func scheduleHistoryUpdate(for tab: Tab) {
        let key = "\(tab.url.absoluteString)|\(tab.title)"
        guard key != lastRecordedHistoryKey else { return }

        historyUpdateWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self, weak tab] in
            guard let self, let tab else { return }
            let latestKey = "\(tab.url.absoluteString)|\(tab.title)"
            guard latestKey != self.lastRecordedHistoryKey else { return }
            self.lastRecordedHistoryKey = latestKey
            tab.updateHistory()
        }
        historyUpdateWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: workItem)
    }

    private func handleMediaEventMessage(_ body: Any?, for tab: Tab) {
        guard let payloadBody = body as? String,
              let data = payloadBody.data(using: .utf8),
              let payload = try? JSONDecoder().decode(MediaEventPayload.self, from: data)
        else {
            return
        }

        MainActor.assumeIsolated {
            mediaController?.receive(event: payload, from: tab)
        }
    }

    private func extractDominantColor(from cgImage: CGImage) -> NSColor? {
        guard cgImage.width > 0, cgImage.height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = context.data else { return nil }

        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let alphaByte = pixels[3]
        // Ignore transparent/unpainted snapshots so they don't resolve as black
        guard alphaByte >= 25 else { return nil }

        let alpha = CGFloat(alphaByte) / 255.0
        let red = min(1.0, (CGFloat(pixels[0]) / 255.0) / alpha)
        let green = min(1.0, (CGFloat(pixels[1]) / 255.0) / alpha)
        let blue = min(1.0, (CGFloat(pixels[2]) / 255.0) / alpha)
        return NSColor(red: red, green: green, blue: blue, alpha: 1.0)
    }
}
