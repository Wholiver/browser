//
//  DefaultBrowserManager.swift
//  vellum
//
//  Created by keni on 9/30/25.
//

import AppKit
import Combine
import CoreServices

class DefaultBrowserManager: ObservableObject {
    static let shared = DefaultBrowserManager()

    @Published var isDefault: Bool = false

    private var activeObserver: NSObjectProtocol?
    private let checkQueue = DispatchQueue(label: "com.vellumbrowser.default-browser-check", qos: .utility)

    private init() {
        refreshAsync()
        // Event-driven check whenever user returns to Vellum (e.g. from System Settings)
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshAsync()
        }
    }

    deinit {
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }

    func refreshAsync() {
        checkQueue.async { [weak self] in
            let newValue = Self.checkIsDefault()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if newValue != self.isDefault {
                    self.isDefault = newValue
                }
            }
        }
    }

    static func checkIsDefault() -> Bool {
        guard let testURL = URL(string: "http://example.com"),
              let appURL = NSWorkspace.shared.urlForApplication(toOpen: testURL),
              let appBundle = Bundle(url: appURL)
        else {
            return false
        }

        return appBundle.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    static func requestSetAsDefault() {
        guard let bundleID = Bundle.main.bundleIdentifier as CFString? else { return }
        LSSetDefaultHandlerForURLScheme("http" as CFString, bundleID)
        LSSetDefaultHandlerForURLScheme("https" as CFString, bundleID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            DefaultBrowserManager.shared.refreshAsync()
        }
    }
}
