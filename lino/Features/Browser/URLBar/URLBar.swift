import AppKit
import SwiftUI

// MARK: - URLBar

struct URLBar: View {
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var sidebarManager: SidebarManager
    @EnvironmentObject var toolbarManager: ToolbarManager
    @EnvironmentObject var toastManager: ToastManager
    @EnvironmentObject var historyManager: HistoryManager
    @EnvironmentObject var downloadManager: DownloadManager
    @EnvironmentObject var privacyMode: PrivacyMode

    @Environment(\.theme) private var theme
    @Environment(\.window) private var window

    // Display mode state
    @State private var showCopiedAnimation = false
    @State private var startWheelAnimation = false

    // Inline launcher state
    @StateObject private var launcherViewModel = LauncherViewModel()
    @State private var launcherInput = ""
    @FocusState private var isLauncherFocused: Bool
    @State private var mouseHasMoved = false
    @State private var mouseMonitor: Any?
    @State private var suppressInitialSearch = false

    let onSidebarToggle: () -> Void

    private var isEditing: Bool {
        appState.isURLBarEditing
    }

    // MARK: - Helpers

    private func effectiveBackgroundColor(for tab: Tab) -> Color {
        tab.hasCustomBackgroundColor ? tab.backgroundColor : theme.background
    }

    private func getForegroundColor(_ tab: Tab) -> Color {
        let nsColor = NSColor(effectiveBackgroundColor(for: tab))
        if let srgb = nsColor.usingColorSpace(.sRGB) {
            let luminance = 0.299 * srgb.redComponent + 0.587 * srgb.greenComponent + 0.114 * srgb.blueComponent
            return luminance < 0.5 ? .white : .black
        }
        return .black
    }

    private func triggerCopy(_ text: String) {
        ClipboardUtils.triggerCopy(
            text,
            showCopiedAnimation: $showCopiedAnimation,
            startWheelAnimation: $startWheelAnimation
        )
    }

    var buttonForegroundColor: Color {
        return tabManager.activeTab.map { getForegroundColor($0).opacity(0.5) } ?? .gray
    }

    private func shareCurrentPage(tab: Tab, sourceView: NSView, sourceRect: NSRect) {
        let url = tab.url
        let title = tab.title.isEmpty ? "Shared from Lino" : tab.title
        let items: [Any] = [title, url]
        let picker = NSSharingServicePicker(items: items)
        picker.delegate = nil
        DispatchQueue.main.async {
            picker.show(relativeTo: sourceRect, of: sourceView, preferredEdge: .minY)
        }
    }

    // MARK: - Inline Launcher

    private func startEditing() {
        guard !isEditing else { return }
        // Pre-fill input before animation so the text field isn't empty on appear
        if let tab = tabManager.activeTab {
            launcherInput = tab.url.absoluteString
        }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.9)) {
            appState.isURLBarEditing = true
        }
    }

    private func setupInlineLauncher() {
        suppressInitialSearch = true
        if launcherInput.isEmpty, let tab = tabManager.activeTab {
            launcherInput = tab.url.absoluteString
        }
        launcherViewModel.searchEngineService.setTheme(theme)
        launcherViewModel.configure(
            tabManager: tabManager,
            historyManager: historyManager,
            downloadManager: downloadManager,
            appState: appState,
            privacyMode: privacyMode,
            onSubmit: onLauncherSubmit,
            onDismiss: dismissEditing,
            navigateInCurrentTab: true
        )

        DispatchQueue.main.async {
            isLauncherFocused = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            suppressInitialSearch = false
        }

        mouseHasMoved = false
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
                mouseHasMoved = true
                if let monitor = mouseMonitor {
                    NSEvent.removeMonitor(monitor)
                    mouseMonitor = nil
                }
                return event
            }
        }
    }

    private func cleanupInlineLauncher() {
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
        DispatchQueue.main.async {
            guard !appState.isURLBarEditing else { return }
            isLauncherFocused = false
            mouseHasMoved = false
            suppressInitialSearch = false
            launcherInput = ""
            launcherViewModel.reset()
        }
    }

    private func dismissEditing() {
        DispatchQueue.main.async {
            guard appState.isURLBarEditing else { return }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.9)) {
                appState.isURLBarEditing = false
            }
        }
    }

    private func onLauncherSubmit(_ newInput: String? = nil) {
        let correctInput = newInput ?? launcherInput

        if let defaultEngine = launcherViewModel.searchEngineService.getDefaultSearchEngine(
            for: tabManager.activeContainer?.id
        ) {
            let customEngine = launcherViewModel.searchEngineService.settings.customSearchEngines
                .first { $0.searchURL == defaultEngine.searchURL }
            let match = defaultEngine.toLauncherMatch(
                originalAlias: correctInput,
                customEngine: customEngine
            )
            if let url = launcherViewModel.searchEngineService.createSearchURL(for: match, query: correctInput) {
                tabManager.activeTab?.loadURL(url.absoluteString)
            }
        }
        dismissEditing()
    }

    // MARK: - Body

    var body: some View {
        if let tab = tabManager.activeTab {
            let baseFg = getForegroundColor(tab)
            let btnFg = baseFg.opacity(0.5)
            HStack(spacing: 4) {
                if toolbarManager.isToolbarHidden || sidebarManager.sidebarPosition == .secondary {
                    WindowControls(isFullscreen: appState.isFullscreen)
                }

                if sidebarManager.sidebarPosition == .primary {
                    URLBarButton(
                        systemName: "sidebar.left",
                        isEnabled: true,
                        foregroundColor: btnFg,
                        action: onSidebarToggle
                    )
                    .linoShortcutHelp("Toggle Sidebar", for: KeyboardShortcuts.App.toggleSidebar)
                }

                URLBarNavButtons(tab: tab, navState: tab.navigationState, btnFg: btnFg)

                // URL field area - morphs between display and launcher input
                Group {
                    if isEditing {
                        inlineLauncherInput(tab: tab, baseFg: baseFg, btnFg: btnFg)
                            .transition(.opacity)
                    } else {
                        urlDisplayField(tab: tab, btnFg: btnFg)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .top) {
                    if isEditing {
                        suggestionsOverlay()
                            .offset(y: 38)
                            .transition(.opacity.combined(with: .offset(y: -6)))
                    }
                }
                .zIndex(1)

                URLBarPasswordButton(
                    tab: tab,
                    foregroundColor: btnFg
                )

                URLBarMenuButton(
                    tab: tab,
                    foregroundColor: btnFg,
                    onShare: { sourceView, sourceRect in
                        if let activeTab = tabManager.activeTab {
                            shareCurrentPage(tab: activeTab, sourceView: sourceView, sourceRect: sourceRect)
                        }
                    }
                )

                if sidebarManager.sidebarPosition == .secondary {
                    URLBarButton(
                        systemName: "sidebar.right",
                        isEnabled: true,
                        foregroundColor: btnFg,
                        action: onSidebarToggle
                    )
                    .linoShortcutHelp("Toggle Sidebar", for: KeyboardShortcuts.App.toggleSidebar)
                }
            }
            .padding(4)
            .background(
                Rectangle()
                    .fill(effectiveBackgroundColor(for: tab))
                    .animation(.easeOut(duration: 0.2), value: tab.backgroundColorHex)
            )
            .animation(.spring(response: 0.24, dampingFraction: 0.9), value: isEditing)
            // Hidden button for keyboard shortcut
            .overlay(
                Button("") { startEditing() }
                    .linoShortcut(KeyboardShortcuts.Address.focus)
                    .opacity(0)
                    .allowsHitTesting(false)
            )
            .onChange(of: tabManager.activeTab?.id) { _, _ in
                if isEditing { dismissEditing() }
            }
            .onChange(of: appState.showLauncher) { _, newValue in
                // Dismiss URL bar editing if the center launcher is opened
                if newValue, isEditing { dismissEditing() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .copyAddressURL)) { note in
                if let sender = note.object as? NSWindow, let win = window, sender !== win { return }
                if let activeTab = tabManager.activeTab {
                    ClipboardUtils.copyWithToast(
                        activeTab.url.absoluteString,
                        toastManager: toastManager
                    )
                }
            }
        }
    }

    // MARK: - URL Display Field (non-editing)

    private func urlDisplayField(tab: Tab, btnFg: Color) -> some View {
        HStack(spacing: 8) {
            // Security / loading indicator (isolated observer for live loading state)
            URLBarLoadingIndicator(tab: tab, navState: tab.navigationState, btnFg: btnFg)

            ZStack(alignment: .leading) {
                CopiedURLOverlay(
                    foregroundColor: btnFg,
                    showCopiedAnimation: $showCopiedAnimation,
                    startWheelAnimation: $startWheelAnimation
                )

                // URL display
                let parts = URLDisplayUtils.displayParts(
                    url: tab.url,
                    title: tab.title,
                    showFull: toolbarManager.showFullURL
                )
                HStack(spacing: 0) {
                    Text(parts.host)
                        .font(.system(size: 14))
                        .foregroundColor(btnFg)
                    if let title = parts.title {
                        Text(" / \(title)")
                            .font(.system(size: 14))
                            .foregroundColor(btnFg.opacity(0.6))
                    }
                    Spacer()
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(showCopiedAnimation ? 0 : 1)
                .offset(y: showCopiedAnimation ? (startWheelAnimation ? -12 : 12) : 0)
                .animation(.easeOut(duration: 0.3), value: showCopiedAnimation)
                .animation(.easeOut(duration: 0.3), value: startWheelAnimation)
            }
            .font(.system(size: 14))
            .foregroundColor(btnFg)
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                if let activeTab = tabManager.activeTab {
                    triggerCopy(activeTab.url.absoluteString)
                }
            } label: {
                Image(systemName: "link")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(btnFg)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .linoShortcutHelp("Copy URL", for: KeyboardShortcuts.Address.copyURL)
            .accessibilityLabel(Text("Copy URL"))
        }
        .frame(height: 30)
        .padding(.horizontal, 8)
        .background(
            ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                .fill(btnFg.opacity(0.08))
        )
        .contentShape(Rectangle())
        .onTapGesture { startEditing() }
    }

    // MARK: - Inline Launcher Input (editing)

    private func inlineLauncherInput(tab: Tab, baseFg: Color, btnFg: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isValidURL(launcherInput) ? "globe" : "magnifyingglass")
                .font(.system(size: 12))
                .foregroundColor(btnFg)
                .frame(width: 16, height: 16)

            LauncherTextField(
                text: $launcherInput,
                font: NSFont.systemFont(ofSize: 14, weight: .regular),
                onTab: {},
                onSubmit: {
                    launcherViewModel.executeCommand()
                },
                onDelete: { false },
                onMoveUp: {
                    launcherViewModel.moveFocusedElement(.up)
                },
                onMoveDown: {
                    launcherViewModel.moveFocusedElement(.down)
                },
                cursorColor: baseFg.opacity(0.8),
                textColor: baseFg.opacity(0.7),
                placeholder: "Search the web or enter URL..."
            )
            .textFieldStyle(PlainTextFieldStyle())
            .focused($isLauncherFocused)
            .onChange(of: launcherInput) { _, newValue in
                launcherViewModel.currentText = newValue
                guard !suppressInitialSearch else { return }
                launcherViewModel.searchHandler(newValue)
            }
            .onKeyPress(.escape) {
                dismissEditing()
                return .handled
            }
        }
        .onAppear {
            setupInlineLauncher()
        }
        .onDisappear {
            cleanupInlineLauncher()
        }
        .frame(height: 30)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                .fill(btnFg.opacity(0.08))
                .overlay(
                    ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            btnFg.opacity(0.1),
                            lineWidth: 1.2
                        )
                )
        )
    }

    // MARK: - Suggestions Overlay

    @ViewBuilder
    private func suggestionsOverlay() -> some View {
        if !launcherViewModel.suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(launcherViewModel.suggestions) { suggestion in
                    LauncherSuggestionItem(
                        suggestion: suggestion,
                        focusedElement: $launcherViewModel.focusedElement
                    )
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.launcherMainBackground)
            .background(BlurEffectView(material: .popover, blendingMode: .withinWindow))
            .clipShape(ConditionallyConcentricRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                ConditionallyConcentricRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(theme.foreground.opacity(0.05), lineWidth: 1)
                    .padding(0.25)
            )
            .shadow(color: .black.opacity(0.1), radius: 20, x: 0, y: 10)
            .environment(\.launcherMouseHasMoved, mouseHasMoved)
        }
    }
}

private struct URLBarNavButtons: View {
    let tab: Tab
    @ObservedObject var navState: TabNavigationState
    let btnFg: Color

    var body: some View {
        URLBarButton(
            systemName: "chevron.left",
            isEnabled: navState.canGoBack,
            foregroundColor: btnFg,
            action: { tab.goBack() }
        )
        .linoShortcutHelp("Go Back", for: KeyboardShortcuts.Navigation.back)

        URLBarButton(
            systemName: "chevron.right",
            isEnabled: navState.canGoForward,
            foregroundColor: btnFg,
            action: { tab.goForward() }
        )
        .linoShortcutHelp("Go Forward", for: KeyboardShortcuts.Navigation.forward)

        URLBarButton(
            systemName: "arrow.clockwise",
            isEnabled: true,
            foregroundColor: btnFg,
            action: { tab.reload() }
        )
        .linoShortcutHelp("Reload This Page", for: KeyboardShortcuts.Navigation.reload)
    }
}

private struct URLBarLoadingIndicator: View {
    let tab: Tab
    @ObservedObject var navState: TabNavigationState
    let btnFg: Color

    var body: some View {
        ZStack {
            if navState.isLoading {
                ProgressView()
                    .tint(btnFg)
                    .scaleEffect(0.5)
            } else {
                Image(systemName: tab.url.scheme == "https" ? "shield.lefthalf.filled" : "globe")
                    .font(.system(size: 12))
                    .foregroundColor(btnFg)
            }
        }
        .frame(width: 16, height: 16)
    }
}
