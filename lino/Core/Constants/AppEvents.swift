import Foundation

extension Notification.Name {
    static let toggleSidebar = Notification.Name("ToggleSidebar")
    static let toggleSidebarPosition = Notification.Name("ToggleSidebarPosition")
    static let copyAddressURL = Notification.Name("CopyAddressURL")

    static let showLauncher = Notification.Name("ShowLauncher")
    static let closeActiveTab = Notification.Name("CloseActiveTab")
    static let restoreLastTab = Notification.Name("RestoreLastTab")
    static let findInPage = Notification.Name("FindInPage")
    static let toggleFullURL = Notification.Name("ToggleFullURL")
    static let reloadPage = Notification.Name("ReloadPage")
    static let goBack = Notification.Name("GoBack")
    static let goForward = Notification.Name("GoForward")
    /// Posted when a tab finishes a navigation (including bfcache back/forward).
    static let tabDidFinishNavigation = Notification.Name("TabDidFinishNavigation")
    static let togglePinTab = Notification.Name("TogglePinTab")
    static let nextTab = Notification.Name("NextTab")
    static let previousTab = Notification.Name("PreviousTab")
    static let toggleToolbar = Notification.Name("ToggleToolbar")
    static let selectTabAtIndex = Notification.Name("SelectTabAtIndex") // userInfo: ["index": Int]

    // Per-window settings/events
    static let setAppearance = Notification.Name("SetAppearance") // userInfo: ["appearance": String]
    static let checkForUpdates = Notification.Name("CheckForUpdates")

    /// AppDelegate → UI routing
    static let openURL = Notification.Name("OpenURL") // userInfo: ["url": URL]

    // Cache and cookies
    static let clearCacheAndReload = Notification.Name("ClearCacheAndReload")
    static let clearCookiesAndReload = Notification.Name("ClearCookiesAndReload")
    static let spacePrivacySettingsChanged = Notification.Name("SpacePrivacySettingsChanged")
    static let adBlockRulesDidUpdate = Notification.Name("AdBlockRulesDidUpdate")
    static let spaceEnvironmentSettingsChanged = Notification.Name("SpaceEnvironmentSettingsChanged")
    static let singBoxDidRestart = Notification.Name("SingBoxDidRestart")

    /// Developer tools & zoom
    static let openDevTools = Notification.Name("OpenDevTools")
    static let zoomIn = Notification.Name("ZoomIn")
    static let zoomOut = Notification.Name("ZoomOut")
    static let zoomReset = Notification.Name("ZoomReset")

    /// App lifecycle
    static let quitRequested = Notification.Name("QuitRequested")
    static let openSettingsWindow = Notification.Name("OpenSettingsWindow")
    static let openWelcomeWindow = Notification.Name("OpenWelcomeWindow")
    static let browserDataDidImport = Notification.Name("BrowserDataDidImport")
}
