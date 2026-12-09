import AppKit
import Combine
import SwiftUI

/// Bridges the native AppKit `BrowserShellViewController` into SwiftUI `WindowGroup`.
struct BrowserShellRepresentable: NSViewControllerRepresentable {
    let services: WindowServicesHost

    func makeNSViewController(context: Context) -> BrowserShellViewController {
        BrowserShellViewController(services: services)
    }

    func updateNSViewController(_ nsViewController: BrowserShellViewController, context: Context) {}
}

/// Apple-native `NSSplitView` with zero drawn gap (0pt) and invisible divider;
/// drag hit-testing is provided via `effectiveRect` on `LinoSplitViewController`.
private final class LinoSplitView: NSSplitView {
    override var dividerColor: NSColor { .clear }
    override var dividerThickness: CGFloat { 0 }

    override func drawDivider(in rect: NSRect) {
        // Intentionally empty: zero visible hairline between sidebar and browser card.
    }
}

/// Preserves `NSSplitViewController` as its own `NSSplitViewDelegate` so native collapse,
/// min/max thickness, and holding priority work out of the box while notifying on resize.
private final class LinoSplitViewController: NSSplitViewController {
    var onDidResizeSubviews: (() -> Void)?

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onDidResizeSubviews?()
    }

    override func splitView(
        _ splitView: NSSplitView,
        effectiveRect proposedEffectiveRect: NSRect,
        forDrawnRect drawnRect: NSRect,
        ofDividerAt dividerIndex: Int
    ) -> NSRect {
        NSRect(
            x: drawnRect.minX - 4,
            y: drawnRect.minY,
            width: 8,
            height: drawnRect.height
        )
    }
}

/// Native AppKit window shell built on `NSSplitViewController`.
///
/// Replaces custom SwiftUI `SplitView`/`CursorModifier` and full-window SwiftUI overlay stacks
/// so `WKWebView` lives in an independent pure AppKit pane with zero SwiftUI overlay overhead
/// during normal browsing.
@MainActor
final class BrowserShellViewController: NSViewController {
    private let services: WindowServicesHost
    private let backgroundEffectView = NSVisualEffectView()
    private let backgroundTintView = NSView()
    private let backgroundMediaHostView = BackgroundMediaHostView(frame: .zero)
    private let cardShadowView = CardShadowNSView(frame: .zero)

    private let splitViewController = LinoSplitViewController()
    private let linoSplitView = LinoSplitView()
    private let contentPaneVC: BrowserContentPaneViewController
    private var sidebarHostingController: NSHostingController<AnyView>!
    private var sidebarItem: NSSplitViewItem!
    private var contentItem: NSSplitViewItem!

    private var windowOverlayHostingView: PassThroughHostingView<AnyView>!
    /// Toasts live in their own pass-through host so a download toast never blocks
    /// sidebar / content clicks the way the modal overlay layer would.
    private var toastOverlayHostingView: PassThroughHostingView<AnyView>!
    /// Topmost hitTest-nil overlay that captures Finder file drops and forwards them
    /// to the WKWebView under the cursor (cmux / SkimDown pattern).
    private let fileDropOverlayView = FileDropOverlayView(frame: .zero)
    private let overlayState = WindowOverlayUIState()
    private let sidebarEdgeTriggerView = EdgeHoverTriggerNSView()
    private let urlBarEdgeTriggerView = EdgeHoverTriggerNSView()
    private var overlayHideWorkItem: DispatchWorkItem?

    private weak var observedWindow: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private var lastAppliedFullscreen: Bool?
    private var isProgrammaticSplitUpdate = false
    private var hasAppliedInitialSplitWidth = false

    private static let removeShieldJS = "document.getElementById('lino-sb-shield')?.remove();"
    /// Clears shields restored from bfcache / SPA history so leftover DOM layers
    /// cannot keep eating dragenter after the user navigates back.
    private static let installShieldJanitorJS = """
    (function() {
        if (window.__linoShieldJanitor) return;
        window.__linoShieldJanitor = true;
        var purge = function() {
            var e = document.getElementById('lino-sb-shield');
            if (e) e.remove();
        };
        window.addEventListener('pageshow', purge);
        window.addEventListener('pagehide', purge);
        document.addEventListener('visibilitychange', function() {
            if (document.visibilityState === 'visible') purge();
        });
    })();
    """

    init(services: WindowServicesHost) {
        self.services = services
        self.contentPaneVC = BrowserContentPaneViewController(services: services)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func loadView() {
        let root = ShellRootNSView()
        root.onLayout = { [weak self] in
            self?.layoutSubviews()
        }
        root.onAppearanceChange = { [weak self] in
            self?.applyBackgroundTint()
        }
        root.onWindowChange = { [weak self] window in
            self?.handleWindowChange(window)
        }
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupHierarchy()
        bindState()
        syncAll()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        handleWindowChange(view.window)
        applyInitialSidebarWidthIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.applySidebarWidth()
            self?.syncCardShadowFrame()
        }
        restoreInitialActiveTabIfNeeded()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if view.window == nil {
            services.unregisterHandlers()
        }
    }

    // MARK: - Setup

    private func setupHierarchy() {
        backgroundEffectView.material = .underWindowBackground
        backgroundEffectView.blendingMode = .behindWindow
        backgroundEffectView.state = .followsWindowActiveState

        backgroundTintView.wantsLayer = true

        sidebarHostingController = NSHostingController(rootView: buildSidebarRoot())
        sidebarHostingController.safeAreaRegions = []
        sidebarHostingController.view.wantsLayer = true
        sidebarHostingController.view.layer?.backgroundColor = NSColor.clear.cgColor

        linoSplitView.isVertical = true
        linoSplitView.dividerStyle = .thin
        splitViewController.splitView = linoSplitView
        splitViewController.onDidResizeSubviews = { [weak self] in
            self?.handleSplitViewDidResize()
        }

        sidebarItem = NSSplitViewItem(viewController: sidebarHostingController)
        sidebarItem.minimumThickness = SidebarManager.minSidebarWidth
        sidebarItem.maximumThickness = SidebarManager.maxSidebarWidth
        sidebarItem.holdingPriority = .defaultHigh
        sidebarItem.canCollapse = true
        sidebarItem.isCollapsed = services.sidebarManager.isSidebarHidden

        contentItem = NSSplitViewItem(viewController: contentPaneVC)
        contentItem.minimumThickness = 360
        contentItem.holdingPriority = .defaultLow
        contentPaneVC.onCardGeometryDidChange = { [weak self] in
            self?.syncCardShadowFrame()
        }

        configureSplitOrder(for: services.sidebarManager.sidebarPosition)

        addChild(splitViewController)

        windowOverlayHostingView = PassThroughHostingView(rootView: buildWindowOverlayRoot())
        windowOverlayHostingView.safeAreaRegions = []
        windowOverlayHostingView.wantsLayer = true
        windowOverlayHostingView.layer?.backgroundColor = NSColor.clear.cgColor
        windowOverlayHostingView.isHidden = true

        toastOverlayHostingView = PassThroughHostingView(rootView: buildToastOverlayRoot())
        toastOverlayHostingView.safeAreaRegions = []
        toastOverlayHostingView.wantsLayer = true
        toastOverlayHostingView.layer?.backgroundColor = NSColor.clear.cgColor
        toastOverlayHostingView.isHidden = true

        sidebarEdgeTriggerView.isHidden = true
        sidebarEdgeTriggerView.onHoverEntered = { [weak self] in
            guard let self, self.services.sidebarManager.isSidebarHidden else { return }
            self.overlayState.isMouseOverSidebar = true
            self.overlayState.showFloatingSidebar = true
            self.syncWindowOverlayVisibility()
        }

        urlBarEdgeTriggerView.isHidden = true
        urlBarEdgeTriggerView.onHoverEntered = { [weak self] in
            guard let self,
                  self.services.toolbarManager.isToolbarHidden,
                  self.services.sidebarManager.sidebarPosition != .primary
            else { return }
            self.overlayState.isMouseOverURLBar = true
            self.overlayState.showFloatingURLBar = true
            self.syncWindowOverlayVisibility()
        }

        view.addSubview(backgroundEffectView)
        view.addSubview(backgroundTintView)
        view.addSubview(backgroundMediaHostView)
        view.addSubview(cardShadowView)
        view.addSubview(splitViewController.view)
        view.addSubview(sidebarEdgeTriggerView)
        view.addSubview(urlBarEdgeTriggerView)
        view.addSubview(windowOverlayHostingView)
        view.addSubview(toastOverlayHostingView)
        // Must stay above all SwiftUI overlay hosts so AppKit DnD Z-order hits here first.
        view.addSubview(fileDropOverlayView)

        applyBackgroundTint()
    }

    private func buildSidebarRoot() -> AnyView {
        services.wrapWithEnvironment(
            SidebarView(),
            window: observedWindow
        )
    }

    private func buildWindowOverlayRoot() -> AnyView {
        services.wrapWithEnvironment(
            WindowOverlaysSwiftUIView(overlayState: overlayState),
            window: observedWindow
        )
    }

    private func buildToastOverlayRoot() -> AnyView {
        services.wrapWithEnvironment(
            ToastOverlaySwiftUIView(),
            window: observedWindow
        )
    }

    private func configureSplitOrder(for position: SidebarPosition) {
        isProgrammaticSplitUpdate = true
        defer { isProgrammaticSplitUpdate = false }

        let desiredItems = position == .primary
            ? [sidebarItem!, contentItem!]
            : [contentItem!, sidebarItem!]
        if splitViewController.splitViewItems != desiredItems {
            for item in splitViewController.splitViewItems {
                splitViewController.removeSplitViewItem(item)
            }
            for item in desiredItems {
                splitViewController.addSplitViewItem(item)
            }
        }
    }

    // MARK: - Bindings

    private func bindState() {
        services.sidebarManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.syncSidebarState(animated: true)
                    self?.syncWindowOverlayVisibility()
                }
            }
            .store(in: &cancellables)

        services.toolbarManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.syncWindowOverlayVisibility()
                }
            }
            .store(in: &cancellables)

        services.appState.$showLauncher
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncWindowOverlayVisibility() }
            .store(in: &cancellables)

        services.appState.$isFloatingTabSwitchVisible
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncWindowOverlayVisibility() }
            .store(in: &cancellables)

        services.dialogManager.$dialogs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncWindowOverlayVisibility() }
            .store(in: &cancellables)

        ToastManager.shared.$toasts
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncToastOverlayVisibility() }
            .store(in: &cancellables)

        services.mediaController.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.syncBackgroundMediaViews()
                    self?.syncWindowOverlayVisibility()
                }
            }
            .store(in: &cancellables)

        services.downloadManager.$isShowingDownloadsHistory
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isOpen in
                guard let self, self.services.sidebarManager.isSidebarHidden else { return }
                if isOpen {
                    self.overlayState.showFloatingSidebar = true
                } else if !self.overlayState.isMouseOverSidebar {
                    self.overlayState.showFloatingSidebar = false
                }
            }
            .store(in: &cancellables)

        overlayState.$showFloatingSidebar
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                self?.injectSidebarMouseShield(visible: visible)
                self?.syncWindowOverlayVisibility()
            }
            .store(in: &cancellables)

        overlayState.$showFloatingURLBar
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncWindowOverlayVisibility()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .tabDidFinishNavigation)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.resyncSidebarMouseShieldAfterNavigation(for: note.object as? Tab)
            }
            .store(in: &cancellables)

        services.tabManager.$activeTab
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newTab in
                guard let self else { return }
                // Tab switches are a common "come back from another page" path.
                // Clear chrome that expands over WKWebView so the next Finder drop
                // is not sunk into a stale full-card host / find overlay / shield.
                if self.services.appState.isURLBarEditing {
                    self.services.appState.isURLBarEditing = false
                }
                self.services.appState.showFinderIn = nil
                self.injectSidebarMouseShield(visible: self.overlayState.showFloatingSidebar)
                self.forceHideWindowOverlayIfIdle()
                if let tab = newTab, !tab.isWebViewReady {
                    DispatchQueue.main.async {
                        tab.restoreTransientState(
                            historyManager: self.services.historyManager,
                            downloadManager: self.services.downloadManager,
                            tabManager: self.services.tabManager,
                            isPrivate: self.services.privacyMode.isPrivate
                        )
                    }
                }
                self.syncBackgroundMediaViews()
                self.syncWindowOverlayVisibility()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // Cmd-Tab / Stage Manager return: drop any bfcache shield that
                // visibilitychange may have missed.
                guard let self else { return }
                self.injectSidebarMouseShield(visible: self.overlayState.showFloatingSidebar)
                self.forceHideWindowOverlayIfIdle()
            }
            .store(in: &cancellables)

        let toggleSidebarObs = NotificationCenter.default.addObserver(
            forName: .toggleSidebar,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let sender = note.object as? NSWindow, let win = self.observedWindow, sender !== win {
                    return
                }
                self.services.sidebarManager.toggleSidebar()
            }
        }

        let togglePositionObs = NotificationCenter.default.addObserver(
            forName: .toggleSidebarPosition,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let sender = note.object as? NSWindow, let win = self.observedWindow, sender !== win {
                    return
                }
                self.services.sidebarManager.toggleSidebarPosition()
            }
        }

        windowObservers.append(contentsOf: [toggleSidebarObs, togglePositionObs])
    }

    // MARK: - Window Lifecycle & Traffic Lights

    private func handleWindowChange(_ window: NSWindow?) {
        guard observedWindow !== window else { return }
        for observer in windowObservers.dropFirst(2) {
            NotificationCenter.default.removeObserver(observer)
        }
        if windowObservers.count > 2 {
            windowObservers = Array(windowObservers.prefix(2))
        }

        observedWindow = window
        services.window = window
        contentPaneVC.updateHostWindow(window)
        sidebarHostingController.rootView = buildSidebarRoot()
        windowOverlayHostingView.rootView = buildWindowOverlayRoot()
        toastOverlayHostingView.rootView = buildToastOverlayRoot()

        guard let window else { return }

        services.downloadManager.toastManager = ToastManager.shared
        if !services.privacyMode.isPrivate {
            AgentBrowserHostRegistry.shared.register(
                tabManager: services.tabManager,
                historyManager: services.historyManager,
                downloadManager: services.downloadManager
            )
        }
        if services.tabManager.activeTab == nil {
            BrowserEngine.shared.prewarmIfNeeded(spaceID: services.tabManager.activeContainer?.id)
        }

        services.registerHandlers()
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.registerBrowserWindow(window)
        }
        if SettingsStore.shared.autoUpdateEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak updateService = services.updateService] in
                updateService?.checkForUpdatesInBackground()
            }
        }

        let initialFullscreen = window.styleMask.contains(.fullScreen)
        if services.appState.isFullscreen != initialFullscreen {
            services.appState.isFullscreen = initialFullscreen
        }
        lastAppliedFullscreen = nil
        updateTrafficLightsIfNeeded(for: window, isFullscreen: initialFullscreen)

        let enterObs = NotificationCenter.default.addObserver(
            forName: NSWindow.willEnterFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                guard let self, let win = notification.object as? NSWindow else { return }
                if !self.services.appState.isFullscreen {
                    self.services.appState.isFullscreen = true
                }
                self.updateTrafficLightsIfNeeded(for: win, isFullscreen: true)
            }
        }
        let exitObs = NotificationCenter.default.addObserver(
            forName: NSWindow.willExitFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                guard let self, let win = notification.object as? NSWindow else { return }
                if self.services.appState.isFullscreen {
                    self.services.appState.isFullscreen = false
                }
                self.updateTrafficLightsIfNeeded(for: win, isFullscreen: false)
            }
        }
        let closeObs = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.services.unregisterHandlers()
            }
        }
        windowObservers.append(contentsOf: [enterObs, exitObs, closeObs])
    }

    private func updateTrafficLightsIfNeeded(for window: NSWindow, isFullscreen: Bool) {
        guard lastAppliedFullscreen != isFullscreen else { return }
        lastAppliedFullscreen = isFullscreen
        let shouldHide = !isFullscreen
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type) else { continue }
            if button.isHidden != shouldHide {
                button.animator().isHidden = shouldHide
            }
        }
    }

    // MARK: - SplitView Synchronization

    private func syncAll() {
        syncSidebarState(animated: false)
        syncBackgroundMediaViews()
        syncWindowOverlayVisibility()
        syncToastOverlayVisibility()
    }

    private func syncSidebarState(animated: Bool) {
        let manager = services.sidebarManager
        configureSplitOrder(for: manager.sidebarPosition)

        if !manager.isSidebarHidden, overlayState.showFloatingSidebar {
            overlayState.showFloatingSidebar = false
            overlayState.isMouseOverSidebar = false
            injectSidebarMouseShield(visible: false)
        }

        if sidebarItem.isCollapsed != manager.isSidebarHidden {
            isProgrammaticSplitUpdate = true
            if animated {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    sidebarItem.animator().isCollapsed = manager.isSidebarHidden
                }, completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.isProgrammaticSplitUpdate = false
                    }
                })
            } else {
                sidebarItem.isCollapsed = manager.isSidebarHidden
                isProgrammaticSplitUpdate = false
            }
        }

        if !manager.isSidebarHidden {
            applySidebarWidth()
        }
    }

    private func applyInitialSidebarWidthIfNeeded() {
        guard !hasAppliedInitialSplitWidth, view.bounds.width > 0 else { return }
        hasAppliedInitialSplitWidth = true
        applySidebarWidth()
    }

    private func applySidebarWidth() {
        let totalWidth = linoSplitView.bounds.width
        guard totalWidth > SidebarManager.minSidebarWidth + 100, !sidebarItem.isCollapsed else { return }
        let targetWidth = services.sidebarManager.clampedSidebarWidth(for: totalWidth)
        let dividerPos = services.sidebarManager.sidebarPosition == .primary
            ? targetWidth
            : max(360, totalWidth - targetWidth)
        isProgrammaticSplitUpdate = true
        linoSplitView.setPosition(dividerPos, ofDividerAt: 0)
        isProgrammaticSplitUpdate = false
    }

    private func handleSplitViewDidResize() {
        syncCardShadowFrame()
        guard !isProgrammaticSplitUpdate, !sidebarItem.isCollapsed else { return }
        let currentWidth = sidebarHostingController.view.frame.width
        guard currentWidth >= SidebarManager.minSidebarWidth - 1 else { return }
        let maxAllowed = max(
            SidebarManager.minSidebarWidth,
            min(SidebarManager.maxSidebarWidth, linoSplitView.bounds.width * 0.35)
        )
        let persisted = min(max(SidebarManager.minSidebarWidth, currentWidth), maxAllowed)
        if abs(services.sidebarManager.sidebarWidth - Double(persisted)) > 0.5 {
            services.sidebarManager.sidebarWidth = Double(persisted)
        }
    }

    private func syncCardShadowFrame() {
        let clipView = contentPaneVC.cardClipView
        guard clipView.window != nil || clipView.superview != nil else { return }
        let frameInShell = view.convert(clipView.bounds, from: clipView)
        if frameInShell.width > 0, frameInShell.height > 0 {
            if cardShadowView.frame != frameInShell {
                cardShadowView.frame = frameInShell
            }
            cardShadowView.updateShadow(cornerRadius: contentPaneVC.currentCornerRadius)
        }
    }

    // MARK: - Overlays, Media & Shield

    private func syncBackgroundMediaViews() {
        let activeID = services.tabManager.activeTab?.id
        let views = services.mediaController.visibleSessions.compactMap { session -> NSView? in
            guard session.hasVideo, session.tabID != activeID else { return nil }
            return services.mediaController.contentView(for: session.tabID)
        }
        backgroundMediaHostView.sync(contentViews: views)
    }

    private func syncToastOverlayVisibility() {
        toastOverlayHostingView.isHidden = ToastManager.shared.toasts.isEmpty
    }

    private func syncWindowOverlayVisibility() {
        let hasActiveModal = services.appState.showLauncher && services.tabManager.activeTab != nil
        let hasTabSwitcher = services.appState.isFloatingTabSwitchVisible
        let hasDialogs = !services.dialogManager.dialogs.isEmpty
        let sidebarCollapsed = services.sidebarManager.isSidebarHidden
        let floatingURLBarEnabled = services.toolbarManager.isToolbarHidden && services.sidebarManager.sidebarPosition != .primary
        let hasFloatingSidebarOpen = sidebarCollapsed && overlayState.showFloatingSidebar
        let hasFloatingURLBarOpen = floatingURLBarEnabled && overlayState.showFloatingURLBar

        let activeID = services.tabManager.activeTab?.id
        let hasOtherMedia = services.mediaController.visibleSessions.contains { session in
            guard let activeID else { return true }
            return session.tabID != activeID
        }
        let hasMediaOverlay = services.mediaController.isVisible && hasOtherMedia

        // Toasts intentionally excluded — they use `toastOverlayHostingView` so they
        // never keep this modal layer up over the sidebar.
        let needsOverlay = hasActiveModal
            || hasTabSwitcher
            || hasDialogs
            || hasFloatingSidebarOpen
            || hasFloatingURLBarOpen
            || hasMediaOverlay

        // Keep tiny native edge triggers active when collapsed so the full-window SwiftUI overlay stays hidden over WKWebView.
        sidebarEdgeTriggerView.isHidden = !sidebarCollapsed || hasFloatingSidebarOpen
        urlBarEdgeTriggerView.isHidden = !floatingURLBarEnabled || hasFloatingURLBarOpen
        layoutEdgeTriggers()

        overlayHideWorkItem?.cancel()
        overlayHideWorkItem = nil
        if needsOverlay {
            windowOverlayHostingView.isHidden = false
        } else if !windowOverlayHostingView.isHidden {
            let workItem = DispatchWorkItem { [weak self] in
                self?.windowOverlayHostingView.isHidden = true
            }
            overlayHideWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: workItem)
        }
    }

    private func layoutEdgeTriggers() {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let stripWidth: CGFloat = 10
        let sidebarFrame = services.sidebarManager.sidebarPosition == .primary
            ? NSRect(x: 0, y: 0, width: stripWidth, height: bounds.height)
            : NSRect(x: max(0, bounds.width - stripWidth), y: 0, width: stripWidth, height: bounds.height)
        if sidebarEdgeTriggerView.frame != sidebarFrame {
            sidebarEdgeTriggerView.frame = sidebarFrame
        }
        let urlBarStripHeight: CGFloat = 14
        let urlBarFrame = NSRect(x: 0, y: max(0, bounds.height - urlBarStripHeight), width: bounds.width, height: urlBarStripHeight)
        if urlBarEdgeTriggerView.frame != urlBarFrame {
            urlBarEdgeTriggerView.frame = urlBarFrame
        }
    }

    private func restoreInitialActiveTabIfNeeded() {
        if let tab = services.tabManager.activeTab, !tab.isWebViewReady {
            tab.restoreTransientState(
                historyManager: services.historyManager,
                downloadManager: services.downloadManager,
                tabManager: services.tabManager,
                isPrivate: services.privacyMode.isPrivate
            )
        }
    }

    private func injectSidebarMouseShield(visible: Bool) {
        guard let activeTab = services.tabManager.activeTab else { return }
        // Always install the bfcache/pageshow janitor so restored documents
        // drop stale shields even if SwiftUI overlay state lagged behind.
        activeTab.evaluateJavaScript(Self.installShieldJanitorJS)
        if visible {
            let side = services.sidebarManager.sidebarPosition == .primary ? "left" : "right"
            let widthPX = Int(services.sidebarManager.clampedSidebarWidth(for: max(view.bounds.width, 800)))
            activeTab.evaluateJavaScript(
                """
                var e = document.getElementById('lino-sb-shield');
                if (e) e.remove();
                var d = document.createElement('div');
                d.id = 'lino-sb-shield';
                d.style.position = 'fixed';
                d.style.top = '0';
                d.style.\(side) = '0';
                d.style.width = '\(widthPX)px';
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

    /// After back/forward / SPA navigations, force shield DOM to match overlay state.
    private func resyncSidebarMouseShieldAfterNavigation(for tab: Tab?) {
        guard let tab, services.tabManager.activeTab?.id == tab.id else { return }
        injectSidebarMouseShield(visible: overlayState.showFloatingSidebar)
        // URL-bar inline launcher expands a full-card hosting view; leave it up after
        // history navigation and it sinks Finder → page file drops into the overlay.
        if services.appState.isURLBarEditing {
            services.appState.isURLBarEditing = false
        }
        if services.appState.showFinderIn == tab.id {
            services.appState.showFinderIn = nil
        }
        syncWindowOverlayVisibility()
        forceHideWindowOverlayIfIdle()
    }

    /// Hide modal overlay immediately (skip the 0.3s hide animation) so a stale
    /// floating chrome layer cannot keep eating clicks after navigation.
    private func forceHideWindowOverlayIfIdle() {
        overlayHideWorkItem?.cancel()
        overlayHideWorkItem = nil
        let sidebarCollapsed = services.sidebarManager.isSidebarHidden
        let needsOverlay = (services.appState.showLauncher && services.tabManager.activeTab != nil)
            || services.appState.isFloatingTabSwitchVisible
            || !services.dialogManager.dialogs.isEmpty
            || (sidebarCollapsed && overlayState.showFloatingSidebar)
            || (services.toolbarManager.isToolbarHidden
                && services.sidebarManager.sidebarPosition != .primary
                && overlayState.showFloatingURLBar)
            || {
                let activeID = services.tabManager.activeTab?.id
                let hasOtherMedia = services.mediaController.visibleSessions.contains { session in
                    guard let activeID else { return true }
                    return session.tabID != activeID
                }
                return services.mediaController.isVisible && hasOtherMedia
            }()
        if !needsOverlay {
            windowOverlayHostingView.isHidden = true
        }
    }

    // MARK: - Layout & Appearance

    private func applyBackgroundTint() {
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let tint = isDark
            ? NSColor(srgbRed: 20.0 / 255.0, green: 20.0 / 255.0, blue: 20.0 / 255.0, alpha: 0.3)
            : NSColor(srgbRed: 243.0 / 255.0, green: 229.0 / 255.0, blue: 214.0 / 255.0, alpha: 0.3)
        backgroundTintView.layer?.backgroundColor = tint.cgColor
    }

    private func layoutSubviews() {
        let bounds = view.bounds
        if backgroundEffectView.frame != bounds {
            backgroundEffectView.frame = bounds
        }
        if backgroundTintView.frame != bounds {
            backgroundTintView.frame = bounds
        }
        if backgroundMediaHostView.frame != bounds {
            backgroundMediaHostView.frame = bounds
        }
        if splitViewController.view.frame != bounds {
            splitViewController.view.frame = bounds
        }
        if windowOverlayHostingView.frame != bounds {
            windowOverlayHostingView.frame = bounds
        }
        if toastOverlayHostingView.frame != bounds {
            toastOverlayHostingView.frame = bounds
        }
        if fileDropOverlayView.frame != bounds {
            fileDropOverlayView.frame = bounds
        }
        // DnD Z-order: keep the file-drop overlay above every SwiftUI host.
        if view.subviews.last !== fileDropOverlayView {
            view.addSubview(fileDropOverlayView, positioned: .above, relativeTo: nil)
        }
        layoutEdgeTriggers()
        applyInitialSidebarWidthIfNeeded()
        syncCardShadowFrame()
    }
}

private final class EdgeHoverTriggerNSView: NSView {
    var onHoverEntered: (() -> Void)?
    private var trackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverEntered?()
    }
}

// MARK: - Supporting Views & Overlay State

private final class ShellRootNSView: NSView {
    var onLayout: (() -> Void)?
    var onAppearanceChange: (() -> Void)?
    var onWindowChange: ((NSWindow?) -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}

@MainActor
private final class WindowOverlayUIState: ObservableObject {
    @Published var showFloatingSidebar = false
    @Published var isMouseOverSidebar = false
    @Published var showFloatingURLBar = false
    @Published var isMouseOverURLBar = false
}

/// Toast-only overlay. Kept separate from modal chrome so download / status toasts
/// never force the full window overlay up over the sidebar.
private struct ToastOverlaySwiftUIView: View {
    @EnvironmentObject private var toastManager: ToastManager

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toast(manager: toastManager)
            .ignoresSafeArea(.all)
    }
}

/// Consolidated SwiftUI overlay layer for modal / floating / dialog / PiP chrome.
/// Hidden (`isHidden = true`) at the AppKit level whenever none of these are active.
/// Hosted in `PassThroughHostingView` so clear regions never block the sidebar / web content.
private struct WindowOverlaysSwiftUIView: View {
    @ObservedObject var overlayState: WindowOverlayUIState
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var sidebarManager: SidebarManager
    @EnvironmentObject private var toolbarManager: ToolbarManager
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var dialogManager: DialogManager

    var body: some View {
        GeometryReader { rootGeo in
            ZStack(alignment: .top) {
                // Explicit non-hit-testable base so empty overlay regions fall through.
                Color.clear
                    .frame(width: rootGeo.size.width, height: rootGeo.size.height)
                    .allowsHitTesting(false)

                if appState.showLauncher, tabManager.activeTab != nil {
                    LauncherView()
                }
                if appState.isFloatingTabSwitchVisible {
                    FloatingTabSwitcher()
                }

                if sidebarManager.isSidebarHidden {
                    FloatingSidebarOverlay(
                        showFloatingSidebar: $overlayState.showFloatingSidebar,
                        isMouseOverSidebar: $overlayState.isMouseOverSidebar,
                        isDownloadsOpen: downloadManager.isShowingDownloadsHistory
                    )
                }

                if toolbarManager.isToolbarHidden, sidebarManager.sidebarPosition != .primary {
                    FloatingURLBar(
                        showFloatingURLBar: $overlayState.showFloatingURLBar,
                        isMouseOverURLBar: $overlayState.isMouseOverURLBar
                    )
                }

                ShellMediaOverlayContainer(rootSize: rootGeo.size)
            }
            .frame(width: rootGeo.size.width, height: rootGeo.size.height)
            .dialogs(manager: dialogManager)
        }
        .ignoresSafeArea(.all)
        .coordinateSpace(name: "linoBrowserRoot")
    }
}

private struct ShellMediaOverlayContainer: View {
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
