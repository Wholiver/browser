import SwiftUI

struct LinoCommands: Commands {
    @AppStorage("AppAppearance") private var appearanceRaw: String = AppAppearance.system.rawValue
    @AppStorage("ui.sidebar.hidden") private var isSidebarHidden: Bool = false
    @AppStorage("ui.sidebar.position") private var sidebarPosition: SidebarPosition = .primary
    @AppStorage("ui.toolbar.hidden") private var isToolbarHidden: Bool = false
    @AppStorage("ui.toolbar.showfullurl") private var showFullURL: Bool = false
    @ObservedObject private var localizationManager = LocalizationManager.shared
    @ObservedObject private var shortcutManager = CustomKeyboardShortcutManager.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "normal") }
                .keyboardShortcut(KeyboardShortcuts.Window.new.keyboardShortcut)

            Button("New Private Window") { openWindow(id: "private") }
                .keyboardShortcut(KeyboardShortcuts.Window.newPrivate.keyboardShortcut)

            Button("New Tab") {
                NotificationCenter.default.post(name: .showLauncher, object: NSApp.keyWindow)
            }.keyboardShortcut(KeyboardShortcuts.Tabs.new.keyboardShortcut)

            Divider()

            ImportDataButton()

            Divider()

            Button("Close Tab") {
                if let keyWindow = NSApp.keyWindow, isAuxiliaryWindow(keyWindow) {
                    keyWindow.performClose(nil)
                } else {
                    NotificationCenter.default.post(name: .closeActiveTab, object: NSApp.keyWindow)
                }
            }.keyboardShortcut(KeyboardShortcuts.Tabs.close.keyboardShortcut)

            Button("Close Window") {
                NSApp.keyWindow?.performClose(nil)
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
        }

        CommandGroup(after: .undoRedo) {
            Button("Find in Page") {
                NotificationCenter.default.post(name: .findInPage, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Edit.find.keyboardShortcut)

            Divider()

            Button("Copy URL") {
                NotificationCenter.default.post(name: .copyAddressURL, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Address.copyURL.keyboardShortcut)
        }

        CommandGroup(replacing: .sidebar) {
            // APPEARANCE
            Picker("Appearance", selection: Binding(
                get: { AppAppearance(rawValue: appearanceRaw) ?? .system },
                set: { newValue in
                    appearanceRaw = newValue.rawValue
                    NotificationCenter.default.post(
                        name: .setAppearance,
                        object: NSApp.keyWindow,
                        userInfo: ["appearance": newValue.rawValue]
                    )
                }
            )) {
                ForEach(AppAppearance.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Divider()

            // VISIBILITY
            Button(isSidebarHidden ? L10n.string("Show Sidebar") : L10n.string("Hide Sidebar")) {
                NotificationCenter.default.post(name: .toggleSidebar, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.App.toggleSidebar.keyboardShortcut)

            Button(isToolbarHidden ? L10n.string("Show Toolbar") : L10n.string("Hide Toolbar")) {
                NotificationCenter.default.post(name: .toggleToolbar, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.App.toggleToolbar.keyboardShortcut)

            Divider()

            // LAYOUT
            Button(sidebarPosition == .primary ? L10n.string("Right Side Tabs") : L10n.string("Left Side Tabs")) {
                NotificationCenter.default.post(name: .toggleSidebarPosition, object: NSApp.keyWindow)
            }

            Button(showFullURL ? L10n.string("Hide Full URL") : L10n.string("Show Full URL")) {
                NotificationCenter.default.post(name: .toggleFullURL, object: NSApp.keyWindow)
            }
            Divider()
        }

        CommandMenu("Navigation") {
            Button("Reload Page") {
                NotificationCenter.default.post(name: .reloadPage, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Navigation.reload.keyboardShortcut)

            Button("Clear Cache & Reload") {
                NotificationCenter.default.post(name: .clearCacheAndReload, object: NSApp.keyWindow)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])

            Button("Clear Cookies & Reload") {
                NotificationCenter.default.post(name: .clearCookiesAndReload, object: NSApp.keyWindow)
            }
            .keyboardShortcut("r", modifiers: [.command, .option, .shift])

            Divider()

            Button("Back") {
                NotificationCenter.default.post(name: .goBack, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Navigation.back.keyboardShortcut)

            Button("Forward") {
                NotificationCenter.default.post(name: .goForward, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Navigation.forward.keyboardShortcut)

            Divider()

            Button("Zoom In") {
                NotificationCenter.default.post(name: .zoomIn, object: NSApp.keyWindow)
            }
            .keyboardShortcut("=", modifiers: .command)

            Button("Zoom Out") {
                NotificationCenter.default.post(name: .zoomOut, object: NSApp.keyWindow)
            }
            .keyboardShortcut("-", modifiers: .command)

            Button("Actual Size") {
                NotificationCenter.default.post(name: .zoomReset, object: NSApp.keyWindow)
            }
            .keyboardShortcut("0", modifiers: .command)

            Divider()

            Button("Developer Tools") {
                NotificationCenter.default.post(name: .openDevTools, object: NSApp.keyWindow)
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
        }

        CommandMenu("Tabs") {
            Button("Reopen Closed Tab") {
                NotificationCenter.default.post(name: .restoreLastTab, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.restore.keyboardShortcut)

            Divider()

            Button("Pin Tab") {
                NotificationCenter.default.post(name: .togglePinTab, object: NSApp.keyWindow)
            }.keyboardShortcut(KeyboardShortcuts.Tabs.pin.keyboardShortcut)

            Divider()

            Button("Next Tab") {
                NotificationCenter.default.post(name: .nextTab, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.next.keyboardShortcut)

            Button("Previous Tab") {
                NotificationCenter.default.post(name: .previousTab, object: NSApp.keyWindow)
            }
            .keyboardShortcut(KeyboardShortcuts.Tabs.previous.keyboardShortcut)

            Divider()

            // Quick Tab Selection (1–9)
            ForEach(1 ... 9, id: \.self) { index in
                Button("Tab \(index)") {
                    NotificationCenter.default.post(
                        name: .selectTabAtIndex,
                        object: NSApp.keyWindow,
                        userInfo: ["index": index]
                    )
                }
                .keyboardShortcut(KeyboardShortcuts.Tabs.keyboardShortcut(for: index))
            }
        }

        CommandMenu("Passwords") {
            Button("Manage Passwords") {
                UserDefaults.standard.set(
                    SettingsTab.passwords.rawValue,
                    forKey: SettingsContentView.selectedTabDefaultsKey
                )
                openWindow(id: "settings")
            }
        }

        CommandGroup(replacing: .appInfo) {
            Button("About Lino") { showAboutWindow() }
            Button("Check for Updates") {
                NotificationCenter.default.post(
                    name: .checkForUpdates,
                    object: NSApp.keyWindow
                )
            }
        }

        CommandGroup(replacing: .appSettings) {
            Button("Settings...") {
                openWindow(id: "settings")
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .help) {
            Button("Welcome to Lino...") {
                OnboardingWindowController.shared.show(mode: .revisit) { preferredContainerID in
                    if let appDelegate = NSApp.delegate as? AppDelegate {
                        appDelegate.openBrowserWindowAfterOnboarding(preferredContainerId: preferredContainerID)
                    }
                }
            }
        }
    }

    // MARK: - Utility Helpers

    private func isAuxiliaryWindow(_ window: NSWindow) -> Bool {
        let auxiliaryTitles = [
            "Settings", "Passwords", "Welcome",
            L10n.string("Settings"), L10n.string("Passwords"), L10n.string("Welcome")
        ]
        return auxiliaryTitles.contains(window.title)
    }

    private func showAboutWindow() {
        let alert = NSAlert()
        alert.messageText = L10n.string("Lino Browser")
        alert.informativeText = """
        \(L10n.format("Version %@", getAppVersion()))

        \(L10n.string("Fast, secure, and beautiful browser built for macOS."))

        © 2025 Lino Browser
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("OK"))
        alert.runModal()
    }

    private func getAppVersion() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L10n.string("Unknown")
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? L10n.string("Unknown")
        return "\(version) (\(build))"
    }
}
