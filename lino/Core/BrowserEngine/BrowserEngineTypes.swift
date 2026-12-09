import AppKit
import Foundation

enum BrowserWebsiteDataType: Hashable {
    case cookies
    case cache
    case all
}

enum BrowserUserScriptInjectionTime {
    case atDocumentStart
    case atDocumentEnd
}

struct BrowserUserScript {
    let name: String?
    let source: String
    let injectionTime: BrowserUserScriptInjectionTime
    let forMainFrameOnly: Bool
}

struct BrowserScriptMessage {
    let name: String
    let body: Any?
}

struct BrowserOpenPanelOptions {
    let allowsDirectories: Bool
    let allowsMultipleSelection: Bool
}

struct BrowserHTTPAuthenticationChallenge {
    let host: String
    let port: Int
    let realm: String?
    let previousFailureCount: Int
}

enum BrowserPermissionKind {
    case mediaCapture
}

enum BrowserPermissionDecision {
    case grant
    case deny
}

struct BrowserNavigationAction {
    let request: URLRequest
    let modifierFlags: NSEvent.ModifierFlags
}

enum BrowserNavigationActionDisposition {
    case allow
    case cancel
    case openInNewTab
}

enum BrowserNavigationPhase {
    case started
    case committed
    case finished
    case titleUpdated
    case stateUpdated
}

struct BrowserNavigationEvent {
    let phase: BrowserNavigationPhase
    let url: URL?
    let title: String?
    let progress: Double
    let isLoading: Bool
}

struct BrowserSnapshotConfiguration {
    let rect: CGRect?
    let afterScreenUpdates: Bool
    let snapshotWidth: NSNumber?

    init(rect: CGRect?, afterScreenUpdates: Bool, snapshotWidth: NSNumber? = nil) {
        self.rect = rect
        self.afterScreenUpdates = afterScreenUpdates
        self.snapshotWidth = snapshotWidth
    }

    static let full = BrowserSnapshotConfiguration(rect: nil, afterScreenUpdates: false)
}
