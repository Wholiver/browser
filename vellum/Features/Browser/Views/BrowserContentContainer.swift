import SwiftUI

private struct BrowserContentCornerRadiusKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var browserContentCornerRadius: CGFloat {
        get { self[BrowserContentCornerRadiusKey.self] }
        set { self[BrowserContentCornerRadiusKey.self] = newValue }
    }
}

struct BrowserContentContainer<Content: View>: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var sidebarManager: SidebarManager

    let content: () -> Content

    private var isCompleteFullscreen: Bool {
        appState.isFullscreen && sidebarManager.isSidebarHidden
    }

    private var cornerRadius: CGFloat {
        if #available(macOS 26, *) {
            return 13
        } else {
            return 6
        }
    }

    private var effectiveCornerRadius: CGFloat {
        isCompleteFullscreen ? 0 : cornerRadius
    }

    init(
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.content = content
    }

    var body: some View {
        let radius = effectiveCornerRadius
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.browserContentCornerRadius, radius)
            .background {
                if radius > 0 {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(theme.background)
                        .shadow(color: .black.opacity(0.15), radius: radius, x: 0, y: 2)
                }
            }
            .padding(
                isCompleteFullscreen
                    ? EdgeInsets(
                        top: 0,
                        leading: 0,
                        bottom: 0,
                        trailing: 0
                    )
                    : EdgeInsets(
                        top: 6,
                        leading: sidebarManager.sidebarPosition != .primary || sidebarManager.hiddenSidebar
                            .side == .primary ? 6 : 0,
                        bottom: 6,
                        trailing: sidebarManager.sidebarPosition != .secondary || sidebarManager.hiddenSidebar
                            .side == .secondary ? 6 : 0
                    )
            )
            .animation(.spring(response: 0.28, dampingFraction: 0.92), value: isCompleteFullscreen)
            .animation(.spring(response: 0.26, dampingFraction: 0.9), value: sidebarManager.isSidebarHidden)
            .ignoresSafeArea(.all)
    }
}
