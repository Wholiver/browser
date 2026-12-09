import AppKit
import Foundation

/// Opens Settings directly on the Passwords tab instead of presenting a separate standalone window.
@MainActor
func openPasswordsWindow() {
    UserDefaults.standard.set(
        SettingsTab.passwords.rawValue,
        forKey: SettingsContentView.selectedTabDefaultsKey
    )

    if let existingSettings = NSApp.windows.first(where: {
        $0.identifier?.rawValue.contains("settings") == true
            || $0.title == "Settings"
            || $0.title == L10n.string("Settings")
    }) {
        existingSettings.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return
    }

    let hostWindow = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible })
    NotificationCenter.default.post(name: .openSettingsWindow, object: hostWindow)
}
