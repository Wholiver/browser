import SwiftUI

struct BrowserWebContentView: View {
    @Environment(\.theme) var theme
    @Environment(\.browserContentCornerRadius) private var cornerRadius
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var toolbarManager: ToolbarManager
    @ObservedObject var tab: Tab

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !toolbarManager.isToolbarHidden {
                URLBar(
                    onSidebarToggle: {
                        NotificationCenter.default.post(
                            name: .toggleSidebar, object: nil
                        )
                    }
                )
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: cornerRadius,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: cornerRadius,
                        style: .continuous
                    )
                )
                .zIndex(1)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            ZStack {
                webContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if appState.isURLBarEditing {
                    Color.black.opacity(0.15)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            DispatchQueue.main.async {
                                appState.isURLBarEditing = false
                            }
                        }
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.18), value: appState.isURLBarEditing)
        }
    }

    @ViewBuilder
    private var webContent: some View {
        if tab.isWebViewReady {
            if tab.hasNavigationError, let error = tab.navigationError {
                StatusPageView(
                    error: error,
                    failedURL: tab.failedURL,
                    onRetry: { tab.retryNavigation() },
                    onGoBack: tab.canGoBack
                        ? {
                            tab.goBack()
                            tab.clearNavigationError()
                        } : nil,
                    onContinueAnyway: {
                        tab.continueToInsecureSite()
                    }
                )
                .id(tab.id)
            } else if let page = tab.browserPage {
                BrowserPageView(
                    page: page,
                    cornerRadius: cornerRadius,
                    roundTopCorners: toolbarManager.isToolbarHidden
                )
                    .overlay(alignment: .topLeading) {
                        if let triggerState = tab.passwordTriggerOverlayState {
                            PasswordAutofillTriggerView(overlay: triggerState, tab: tab)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if let passwordOverlayState = tab.passwordOverlayState {
                            PasswordAutofillOverlayView(overlay: passwordOverlayState, tab: tab)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if appState.showFinderIn == tab.id {
                            FindView(page: page)
                                .padding(.top, 16)
                                .padding(.trailing, 16)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        HoveredLinkPreviewOverlay(tab: tab)
                    }
            } else {
                ZStack {
                    Rectangle().fill(theme.background)
                    ProgressView().frame(width: 32, height: 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ZStack {
                Rectangle().fill(theme.background)
                ProgressView().frame(width: 32, height: 32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Isolated observer for `tab.hoveredLinkURL` so mouse hover over links does not
/// invalidate `BrowserWebContentView`, `URLBar`, or `BrowserPageView`.
private struct HoveredLinkPreviewOverlay: View {
    @ObservedObject var tab: Tab

    var body: some View {
        if let hovered = tab.hoveredLinkURL, !hovered.isEmpty {
            LinkPreview(text: hovered)
        }
    }
}
