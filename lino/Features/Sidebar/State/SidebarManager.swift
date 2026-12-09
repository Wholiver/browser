import SwiftUI

enum SidebarPosition: String, Hashable {
    case primary
    case secondary
}

@MainActor
class SidebarManager: ObservableObject {
    static let minSidebarWidth: CGFloat = 260
    static let maxSidebarWidth: CGFloat = 480

    @AppStorage("ui.sidebar.hidden") var isSidebarHidden: Bool = false {
        didSet { objectWillChange.send() }
    }
    @AppStorage("ui.sidebar.position") var sidebarPosition: SidebarPosition = .primary {
        didSet { objectWillChange.send() }
    }
    @AppStorage("ui.sidebar.width") var sidebarWidth: Double = 260

    func clampedSidebarWidth(for windowWidth: CGFloat) -> CGFloat {
        let maxAllowed = max(
            Self.minSidebarWidth,
            min(Self.maxSidebarWidth, windowWidth * 0.35)
        )
        return min(max(Self.minSidebarWidth, CGFloat(sidebarWidth)), maxAllowed)
    }

    func toggleSidebar() {
        isSidebarHidden.toggle()
    }

    func toggleSidebarPosition() {
        sidebarPosition = sidebarPosition == .primary ? .secondary : .primary
    }
}
