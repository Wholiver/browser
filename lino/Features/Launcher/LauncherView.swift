import AppKit
import SwiftUI

struct LauncherView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var historyManager: HistoryManager
    @EnvironmentObject var downloadManager: DownloadManager
    @EnvironmentObject var privacyMode: PrivacyMode
    @Environment(\.theme) private var theme

    @StateObject private var viewModel = LauncherViewModel()

    @State private var input = ""
    @State private var isVisible = false
    @State private var isDismissing = false
    @FocusState private var isTextFieldFocused: Bool
    @State private var match: LauncherMatch?
    @State private var mouseHasMoved = false
    @State private var mouseMonitor: Any?

    var clearOverlay: Bool? = false

    private func onTabPress() {
        guard !input.isEmpty else { return }
        if let searchEngine = viewModel.searchEngineService.findSearchEngine(for: input) {
            let customEngine = viewModel.searchEngineService.settings.customSearchEngines
                .first { $0.searchURL == searchEngine.searchURL }
            match = searchEngine.toLauncherMatch(
                originalAlias: input,
                customEngine: customEngine
            )
            input = ""
        }
    }

    private func onSubmit(_ newInput: String? = nil) {
        let correctInput = newInput ?? input
        var engineToUse = match

        if engineToUse == nil,
           let defaultEngine = viewModel.searchEngineService.getDefaultSearchEngine(
               for: tabManager.activeContainer?.id
           )
        {
            let customEngine = viewModel.searchEngineService.settings.customSearchEngines
                .first { $0.searchURL == defaultEngine.searchURL }
            engineToUse = defaultEngine.toLauncherMatch(
                originalAlias: correctInput,
                customEngine: customEngine
            )
        }

        if let engine = engineToUse,
           let url = viewModel.searchEngineService.createSearchURL(for: engine, query: correctInput)
        {
            tabManager
                .openTab(
                    url: url,
                    historyManager: historyManager,
                    downloadManager: downloadManager,
                    isPrivate: privacyMode.isPrivate
                )
        }
        dismissLauncher()
    }

    private func dismissLauncher() {
        guard !isDismissing else { return }
        isDismissing = true
        withAnimation(.easeOut(duration: 0.14)) {
            isVisible = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            appState.showLauncher = false
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            // AppKit scrim keeps dismiss-on-tap working under PassThroughHostingView.
            OverlayScrimRepresentable(opacity: (clearOverlay ?? false) ? 0 : 0.3) {
                if tabManager.activeTab != nil {
                    dismissLauncher()
                }
            }
            .ignoresSafeArea()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(isVisible ? 1.0 : 0.0)
            .animation(.easeOut(duration: 0.18), value: isVisible)
            .allowsHitTesting(!(clearOverlay ?? false))

            LauncherMain(
                text: $input,
                match: $match,
                isFocused: $isTextFieldFocused,
                onTabPress: onTabPress,
                onSubmit: onSubmit,
                viewModel: viewModel
            )
            .gradientAnimatingBorder(
                color: match?.color ?? .clear,
                trigger: match != nil
            )
            .padding(.horizontal, 20)
            .offset(y: isVisible ? 250 : 242)
            .scaleEffect(isVisible ? 1.0 : 0.96)
            .opacity(isVisible ? 1.0 : 0.0)
            .onAppear {
                isDismissing = false
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    isVisible = true
                }
                isTextFieldFocused = true
                if !appState.launcherSearchText.isEmpty {
                    input = appState.launcherSearchText
                    appState.launcherSearchText = ""
                }
                viewModel.searchEngineService.setTheme(theme)
                viewModel.configure(
                    tabManager: tabManager,
                    historyManager: historyManager,
                    downloadManager: downloadManager,
                    appState: appState,
                    privacyMode: privacyMode,
                    onSubmit: onSubmit,
                    onDismiss: { dismissLauncher() }
                )
                mouseHasMoved = false
                mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
                    mouseHasMoved = true
                    if let monitor = mouseMonitor {
                        NSEvent.removeMonitor(monitor)
                        mouseMonitor = nil
                    }
                    return event
                }
            }
            .onDisappear {
                if let monitor = mouseMonitor {
                    NSEvent.removeMonitor(monitor)
                    mouseMonitor = nil
                }
                viewModel.reset()
                input = ""
                match = nil
                isTextFieldFocused = false
            }
            .onChange(of: appState.showLauncher) { _, newValue in
                if newValue {
                    isDismissing = false
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        isVisible = true
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isVisible = false
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.launcherMouseHasMoved, mouseHasMoved)
        .onExitCommand {
            if tabManager.activeTab != nil {
                dismissLauncher()
            }
        }
    }
}
