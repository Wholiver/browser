import AppKit
#if DEBUG && canImport(Inject)
import Inject
#endif
import SwiftUI

struct BrowserView: View {
    @Environment(\.theme) var theme
    @Environment(\.window) private var window
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var historyManager: HistoryManager
    @EnvironmentObject private var privacyMode: PrivacyMode
    @EnvironmentObject private var sidebarManager: SidebarManager
    @EnvironmentObject private var toolbarManager: ToolbarManager

    #if DEBUG && canImport(Inject)
    @ObserveInjection var inject
    #endif

    @State private var isMouseOverURLBar = false
    @State private var showFloatingURLBar = false
    @State private var isMouseOverSidebar = false
    @State private var showFloatingSidebar = false

    // MARK: - Sidebar mouse shield

    private static let removeShieldJS = "document.getElementById('vellum-sb-shield')?.remove();"

    private var clampedSidebarFraction: CGFloat {
        min(
            max(
                sidebarManager.currentFraction.value,
                FloatingSidebarOverlay.minFraction
            ),
            FloatingSidebarOverlay.maxFraction
        )
    }

    /// Injects/removes a transparent shield div in the web page to block
    /// hover effects and cursor changes behind the floating sidebar.
    private func injectSidebarMouseShield(visible: Bool) {
        guard let activeTab = tabManager.activeTab else { return }
        if visible {
            let side = sidebarManager.sidebarPosition == .primary ? "left" : "right"
            let widthVW = clampedSidebarFraction * 100
            activeTab.evaluateJavaScript(
                """
                var e = document.getElementById('vellum-sb-shield');
                if (e) e.remove();
                var d = document.createElement('div');
                d.id = 'vellum-sb-shield';
                d.style.position = 'fixed';
                d.style.top = '0';
                d.style.\(side) = '0';
                d.style.width = '\(widthVW)vw';
                d.style.height = '100vh';
                d.style.zIndex = '2147483647';
                d.style.pointerEvents = 'auto';
                d.style.cursor = 'default';
                document.documentElement.appendChild(d);
                """
            )
        } else {
            activeTab.evaluateJavaScript(Self.removeShieldJS)
        }
    }

    var body: some View {
        GeometryReader { rootGeo in
            ZStack(alignment: .top) {
                BrowserSplitView()
                    .ignoresSafeArea(.all)
                    .background(theme.subtleWindowBackgroundColor)
                    .background(
                        BlurEffectView(material: .underWindowBackground, blendingMode: .behindWindow)
                            .ignoresSafeArea(.all)
                    )
                    .overlay {
                        BrowserModalOverlays()
                    }

                if sidebarManager.isSidebarHidden {
                    FloatingSidebarOverlay(
                        showFloatingSidebar: $showFloatingSidebar,
                        isMouseOverSidebar: $isMouseOverSidebar,
                        sidebarFraction: sidebarManager.currentFraction,
                        isDownloadsOpen: downloadManager.isShowingDownloadsHistory
                    )
                }

                if toolbarManager.isToolbarHidden, sidebarManager.sidebarPosition != .primary {
                    FloatingURLBar(
                        showFloatingURLBar: $showFloatingURLBar,
                        isMouseOverURLBar: $isMouseOverURLBar
                    )
                }

                BrowserMediaOverlayContainer(rootSize: rootGeo.size)
            }
        }
        .ignoresSafeArea(.all)
        .coordinateSpace(name: "vellumBrowserRoot")
        .edgesIgnoringSafeArea(.all)
        .enableInjectionIfDebug()
        .onChange(of: showFloatingSidebar) { _, visible in
            injectSidebarMouseShield(visible: visible)
        }
        .onChange(of: sidebarManager.isSidebarHidden) { _, isHidden in
            // Always remove the mouse shield and reset floating state when sidebar is unhidden
            if !isHidden, showFloatingSidebar {
                showFloatingSidebar = false
                isMouseOverSidebar = false
                injectSidebarMouseShield(visible: false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .toggleSidebar)) { note in
            if let sender = note.object as? NSWindow, let win = window, sender !== win { return }
            sidebarManager.toggleSidebar()
        }
        .onReceive(NotificationCenter.default.publisher(for: .toggleSidebarPosition)) { note in
            if let sender = note.object as? NSWindow, let win = window, sender !== win { return }
            sidebarManager.toggleSidebarPosition()
        }
        .onChange(of: downloadManager.isShowingDownloadsHistory) { _, isOpen in
            if sidebarManager.isSidebarHidden {
                if isOpen {
                    showFloatingSidebar = true
                } else if !isMouseOverSidebar {
                    showFloatingSidebar = false
                }
            }
        }
        .onChange(of: tabManager.activeTab) { oldTab, newTab in
            if showFloatingSidebar {
                oldTab?.evaluateJavaScript(Self.removeShieldJS)
                injectSidebarMouseShield(visible: true)
            }
            if let tab = newTab, !tab.isWebViewReady {
                DispatchQueue.main.async {
                    tab.restoreTransientState(
                        historyManager: historyManager,
                        downloadManager: downloadManager,
                        tabManager: tabManager,
                        isPrivate: privacyMode.isPrivate
                    )
                }
            }
        }
        .onAppear {
            if let tab = tabManager.activeTab, !tab.isWebViewReady {
                tab.restoreTransientState(
                    historyManager: historyManager,
                    downloadManager: downloadManager,
                    tabManager: tabManager,
                    isPrivate: privacyMode.isPrivate
                )
            }
        }
    }
}

/// Isolated overlay observer for Launcher & FloatingTabSwitcher so appState search/toggle mutations
/// do not invalidate the entire BrowserView tree.
private struct BrowserModalOverlays: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager

    var body: some View {
        ZStack {
            if appState.showLauncher, tabManager.activeTab != nil {
                LauncherView()
            }
            if appState.isFloatingTabSwitchVisible {
                FloatingTabSwitcher()
            }
        }
    }
}

/// Isolated observer for MediaController so high-frequency media geometry/session updates
/// do not invalidate BrowserView or BrowserSplitView.
private struct BrowserMediaOverlayContainer: View {
    @EnvironmentObject private var media: MediaController
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var sidebarManager: SidebarManager
    let rootSize: CGSize

    private var shouldShowMediaOverlay: Bool {
        let activeId = tabManager.activeTab?.id
        let hasOtherSession = media.visibleSessions.contains { session in
            guard let activeId else { return true }
            return session.tabID != activeId
        }
        guard media.isVisible, hasOtherSession else { return false }
        if media.isFloating || sidebarManager.isSidebarHidden { return true }
        return media.dockedFrameInWindow.width > 10
    }

    var body: some View {
        if shouldShowMediaOverlay {
            let isDetached = media.isFloating || sidebarManager.isSidebarHidden
            let fallbackWidth = media.dockedFrameInWindow.width > 10 ? media.dockedFrameInWindow.width : media.floatingWidth
            let cardWidth = media.isFloating
                ? max(240, media.floatingWidth)
                : max(240, fallbackWidth)
            let cardHeight = max(68, media.measuredCardHeight)
            let rawOrigin: CGPoint = if media.isFloating {
                media.floatingOrigin ?? CGPoint(
                    x: max(8, rootSize.width - cardWidth - 16),
                    y: max(8, rootSize.height - cardHeight - 16)
                )
            } else if sidebarManager.isSidebarHidden {
                CGPoint(
                    x: 16,
                    y: max(8, rootSize.height - cardHeight - 16)
                )
            } else {
                media.dockedFrameInWindow.origin
            }
            let clampedOrigin = (isDetached && !media.isInteracting)
                ? CGPoint(
                    x: min(max(8, rawOrigin.x), max(8, rootSize.width - cardWidth - 8)),
                    y: min(max(8, rawOrigin.y), max(8, rootSize.height - cardHeight - 8))
                )
                : rawOrigin

            ZStack(alignment: .topLeading) {
                Color.clear
                    .allowsHitTesting(false)
                GlobalMediaPlayer(containerSize: rootSize)
                    .frame(width: cardWidth)
                    .offset(x: clampedOrigin.x, y: clampedOrigin.y)
                    .transaction { transaction in
                        if media.isInteracting {
                            transaction.animation = nil
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea(.all)
        }
    }
}
