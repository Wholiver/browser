import SwiftUI

struct BrowserSplitView: View {
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var sidebarManager: SidebarManager
    @EnvironmentObject var toastManager: ToastManager

    private var targetSide: SplitSide {
        sidebarManager.sidebarPosition == .primary ? .primary : .secondary
    }

    private var splitFraction: FractionHolder {
        sidebarManager.sidebarPosition == .primary
            ? sidebarManager.currentFraction
            : sidebarManager.currentFraction.inverted()
    }

    private func minPF(for width: CGFloat) -> CGFloat {
        let minSidebar = minSidebarFraction(for: width)
        return sidebarManager.sidebarPosition == .primary ? minSidebar : 0.7
    }

    private func minSF(for width: CGFloat) -> CGFloat {
        let minSidebar = minSidebarFraction(for: width)
        return sidebarManager.sidebarPosition == .primary ? 0.7 : minSidebar
    }

    private func minSidebarFraction(for width: CGFloat) -> CGFloat {
        min(0.30, max(0.18, 240.0 / max(width, 1)))
    }

    private var prioritySide: SplitSide {
        sidebarManager.sidebarPosition == .primary ? .primary : .secondary
    }

    var body: some View {
        GeometryReader { geo in
            HSplit(left: { primaryPane() }, right: { secondaryPane() })
                .hide(sidebarManager.hiddenSidebar)
                .splitter { Splitter.invisible() }
                .fraction(splitFraction)
                .constraints(
                    minPFraction: minPF(for: geo.size.width),
                    minSFraction: minSF(for: geo.size.width),
                    priority: prioritySide,
                    dragToHideP: false,
                    dragToHideS: false
                )
                .styling(hideSplitter: true)
        }
    }

    private func primaryPane() -> some View {
        paneContent(
            isSidebarPane: sidebarManager.sidebarPosition == .primary,
            isOtherPaneHidden: sidebarManager.hiddenSidebar.side == .secondary
        )
    }

    private func secondaryPane() -> some View {
        paneContent(
            isSidebarPane: sidebarManager.sidebarPosition == .secondary,
            isOtherPaneHidden: sidebarManager.hiddenSidebar.side == .primary
        )
    }

    @ViewBuilder
    private func paneContent(isSidebarPane: Bool, isOtherPaneHidden: Bool) -> some View {
        if isSidebarPane, !isOtherPaneHidden {
            SidebarView()
        } else {
            contentView()
        }
    }

    private func contentView() -> some View {
        ZStack {
            BackgroundMediaBridgeLayer()
                .allowsHitTesting(false)
                .zIndex(-1)

            Group {
                if let activeTab = tabManager.activeTab {
                    BrowserContentContainer {
                        BrowserWebContentView(tab: activeTab)
                    }
                } else {
                    BrowserContentContainer {
                        HomeView()
                    }
                }
            }
        }
        .toast(manager: toastManager)
    }
}

private struct BackgroundMediaBridgeLayer: View {
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var mediaController: MediaController

    private var backgroundMediaContentViews: [NSView] {
        let activeID = tabManager.activeTab?.id
        return mediaController.visibleSessions.compactMap { session in
            guard session.hasVideo, session.tabID != activeID else { return nil }
            return mediaController.contentView(for: session.tabID)
        }
    }

    var body: some View {
        if !backgroundMediaContentViews.isEmpty {
            BackgroundMediaHostRepresentable(contentViews: backgroundMediaContentViews)
        }
    }
}
