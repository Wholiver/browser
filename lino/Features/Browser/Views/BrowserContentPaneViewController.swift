import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Pure AppKit pass-through `NSHostingView` used only for sparse overlays (such as the
/// Agent cursor) so mouse events and cursor rects fall straight through to `WKWebView`.
final class NonInteractiveHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {
        // Never register cursor rects over WKWebView.
    }
}

/// AppKit modal scrim used above `WKWebView`. Must remain a real hit target even when
/// hosted inside `PassThroughHostingView` (unlike SwiftUI `Color.black.opacity`, whose
/// backing view is indistinguishable from a clear full-bleed filler).
///
/// Presence of any scrim under a `PassThroughHostingView` switches that host into
/// modal mode: all hits are claimed so dialog / launcher buttons stay clickable
/// (SwiftUI often hit-tests the full-bleed overlay ZStack instead of the button leaf).
final class OverlayScrimNSView: NSView {
    var onTap: (() -> Void)?
    var excludedFrame: CGRect = .zero

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.4).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setDimOpacity(_ opacity: CGFloat) {
        layer?.backgroundColor = NSColor.black.withAlphaComponent(opacity).cgColor
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshPassThroughModalScrim(from: self)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        refreshPassThroughModalScrim(from: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(point), !excludedFrame.contains(point) else {
            return nil
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        onTap?()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct OverlayScrimRepresentable: NSViewRepresentable {
    var opacity: CGFloat = 0.4
    var excludedFrame: CGRect = .zero
    var onTap: (() -> Void)?

    func makeNSView(context: Context) -> OverlayScrimNSView {
        let view = OverlayScrimNSView(frame: .zero)
        view.setDimOpacity(opacity)
        view.excludedFrame = excludedFrame
        view.onTap = onTap
        return view
    }

    func updateNSView(_ nsView: OverlayScrimNSView, context: Context) {
        nsView.setDimOpacity(opacity)
        nsView.excludedFrame = excludedFrame
        nsView.onTap = onTap
    }
}

/// Full-window SwiftUI overlay host. Clicks on real chrome are kept; only empty
/// full-window fillers pass through to the split view / `WKWebView` underneath.
///
/// Finder → page file drops are owned by window-level `FileDropOverlayView` (registered
/// types + top Z-order) — do not reintroduce pasteboard / mouse-button hitTest bypasses
/// here; those previously made sidebar and URL-bar buttons appear dead.
final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    /// True while an `OverlayScrimNSView` is installed under this host (dialog / launcher).
    /// Modal mode claims every hit so SwiftUI dialog buttons stay clickable.
    private var hasModalScrim = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        unregisterDraggedTypes()
        refreshModalScrimFlag()
    }

    override func layout() {
        super.layout()
        unregisterDraggedTypes()
        refreshModalScrimFlag()
    }

    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {
        // Allow non-file types (sidebar tab `.onDrop`, etc.). File drops stay with
        // FileDropOverlayView so this host never competes for Finder → page drops.
        let fileTypes: Set<NSPasteboard.PasteboardType> = [
            .fileURL,
            NSPasteboard.PasteboardType("public.file-url"),
            NSPasteboard.PasteboardType("NSFilenamesPboardType"),
            NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
            NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type"),
            NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"),
            NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-name"),
        ]
        let allowed = newTypes.filter { !fileTypes.contains($0) }
        if !allowed.isEmpty {
            super.registerForDraggedTypes(allowed)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if hasModalScrim {
            return super.hitTest(point)
        }
        guard let hit = super.hitTest(point), hit !== self else {
            return nil
        }
        // Default: keep the hit (buttons / sidebar / toasts). Only reject clear
        // full-window empty fillers so the page underneath remains reachable.
        return isEmptyFullWindowFiller(hit) ? nil : hit
    }

    fileprivate func refreshModalScrimFlag() {
        hasModalScrim = Self.containsOverlayScrim(in: self)
    }

    private static func containsOverlayScrim(in root: NSView) -> Bool {
        var stack: [NSView] = root.subviews
        while let view = stack.popLast() {
            if view is OverlayScrimNSView {
                return true
            }
            stack.append(contentsOf: view.subviews)
        }
        return false
    }

    /// True only when the entire hit chain is an empty full-window filler.
    /// Compact chrome (floating sidebar, toast, URL controls) always returns false.
    private func isEmptyFullWindowFiller(_ hit: NSView) -> Bool {
        var current: NSView? = hit
        while let view = current, view !== self {
            if view is OverlayScrimNSView || view is NSControl || view is NSTextView {
                return false
            }
            let className = String(describing: type(of: view))
            if className.contains("ClickNSView")
                || className.contains("NSButton")
                || className.contains("TextField")
                || className.contains("ScrollView")
                || className.contains("CollectionView")
                || className.contains("TableView")
                || className.contains("ListCore")
                || className.contains("Button")
            {
                return false
            }
            if !view.gestureRecognizers.isEmpty {
                return false
            }
            if hasVisibleFill(view) {
                return false
            }
            let frame = view.convert(view.bounds, to: self)
            // Sidebar panels are often full-height but far from full-width — keep them.
            let nearlyFullWidth = frame.width >= bounds.width * 0.9
            let nearlyFullHeight = frame.height >= bounds.height * 0.9
            if !(nearlyFullWidth && nearlyFullHeight) {
                return false
            }
            current = view.superview
        }
        return true
    }

    private func hasVisibleFill(_ view: NSView) -> Bool {
        if view.alphaValue < 0.05 { return false }
        if view is NSVisualEffectView { return true }
        guard let cgColor = view.layer?.backgroundColor,
              let nsColor = NSColor(cgColor: cgColor)
        else {
            return false
        }
        return nsColor.alphaComponent >= 0.05
    }
}

/// Type-erased hook so `OverlayScrimNSView` can refresh any generic PassThrough host.
private protocol PassThroughHostingViewModalMarking: AnyObject {
    func refreshModalScrimFlag()
}

extension PassThroughHostingView: PassThroughHostingViewModalMarking {}

private func refreshPassThroughModalScrim(from view: NSView) {
    var current: NSView? = view
    while let node = current {
        if let host = node as? PassThroughHostingViewModalMarking {
            host.refreshModalScrimFlag()
            return
        }
        current = node.superview
    }
}

/// Pure AppKit browser content pane.
///
/// Hosts `WKWebView` directly inside `BrowserPageHostView` (an `NSView` hierarchy with no
/// SwiftUI `NSHostingView` ancestor or full-screen overlay during normal web browsing), while
/// isolating `URLBar` and transient SwiftUI views (`HomeView`, `StatusPageView`, `FindView`,
/// password autofill) into dedicated `NSHostingView`s that stay disjoint or hidden during
/// regular page interaction and scrolling.
@MainActor
final class BrowserContentPaneViewController: NSViewController {
    private let services: WindowServicesHost
    private weak var hostWindow: NSWindow?

    let cardClipView = NSView()
    private let webViewportView = NSView()
    private let pageHostView = BrowserPageHostView(frame: .zero)
    private let linkPreviewView = LinkPreviewPillNSView(frame: .zero)
    private let agentEdgeGlowView = AgentEdgeGlowNSView(frame: .zero)

    /// Toolbar-height host (expands to full card only while URL editing).
    /// Must be a normal `NSHostingView` — URLBar uses AppKit `ClickNSView` catchers
    /// that break under pass-through filtering. File drops use `FileDropOverlayView`.
    private var urlBarHostingView: NSHostingView<AnyView>!
    private var homeHostingView: NSHostingView<AnyView>!
    /// Find-in-page / password popovers; pass-through outside those chrome regions.
    private var transientOverlayHostingView: PassThroughHostingView<AnyView>!
    private var agentCursorHostingView: NonInteractiveHostingView<AnyView>!

    private let urlBarHeight: CGFloat = 38
    private var cancellables: Set<AnyCancellable> = []
    private var activeTabCancellables: Set<AnyCancellable> = []
    private weak var observedTab: Tab?
    private var mouseEventMonitor: Any?
    private(set) var currentCornerRadius: CGFloat = 0
    private var lastEdgeGlowVisible = false
    private var lastAgentCursorTabID: UUID?

    var onCardGeometryDidChange: (() -> Void)?

    init(services: WindowServicesHost) {
        self.services = services
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let monitor = mouseEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    override func loadView() {
        let root = ContentPaneRootView()
        root.onLayout = { [weak self] in
            self?.layoutSubviews()
        }
        root.onAppearanceChange = { [weak self] in
            self?.applyAppearanceColors()
        }
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupHierarchy()
        bindState()
        startMouseEventMonitoring()
        syncAll()
    }

    func updateHostWindow(_ window: NSWindow?) {
        guard hostWindow !== window else { return }
        hostWindow = window
        rebuildHostedSwiftUIRoots()
    }

    // MARK: - View Hierarchy

    private func setupHierarchy() {
        cardClipView.wantsLayer = true
        cardClipView.layer?.cornerCurve = .continuous

        webViewportView.wantsLayer = true

        agentEdgeGlowView.isHidden = true
        agentEdgeGlowView.alphaValue = 0

        urlBarHostingView = makeHostingView(buildURLBarRoot())
        homeHostingView = makeHostingView(buildHomeRoot())
        transientOverlayHostingView = PassThroughHostingView(rootView: buildTransientOverlayRoot())
        transientOverlayHostingView.safeAreaRegions = []
        transientOverlayHostingView.wantsLayer = true
        transientOverlayHostingView.layer?.backgroundColor = NSColor.clear.cgColor
        agentCursorHostingView = NonInteractiveHostingView(rootView: buildAgentCursorRoot(tabID: nil))
        agentCursorHostingView.safeAreaRegions = []
        agentCursorHostingView.isHidden = true

        webViewportView.addSubview(pageHostView)
        webViewportView.addSubview(linkPreviewView)
        webViewportView.addSubview(agentEdgeGlowView)
        webViewportView.addSubview(agentCursorHostingView)
        webViewportView.addSubview(transientOverlayHostingView)

        cardClipView.addSubview(webViewportView)
        cardClipView.addSubview(homeHostingView)
        cardClipView.addSubview(urlBarHostingView)

        view.addSubview(cardClipView)

        applyAppearanceColors()
    }

    private func makeHostingView(_ rootView: AnyView) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: rootView)
        hosting.safeAreaRegions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        return hosting
    }

    private func rebuildHostedSwiftUIRoots() {
        urlBarHostingView.rootView = buildURLBarRoot()
        homeHostingView.rootView = buildHomeRoot()
        transientOverlayHostingView.rootView = buildTransientOverlayRoot()
        agentCursorHostingView.rootView = buildAgentCursorRoot(tabID: services.tabManager.activeTab?.id)
        lastAgentCursorTabID = services.tabManager.activeTab?.id
    }

    private func buildURLBarRoot() -> AnyView {
        services.wrapWithEnvironment(
            URLBarPaneContainerView(),
            window: hostWindow,
            cornerRadius: currentCornerRadius
        )
    }

    private func buildHomeRoot() -> AnyView {
        services.wrapWithEnvironment(
            HomeView(),
            window: hostWindow,
            cornerRadius: currentCornerRadius
        )
    }

    private func buildTransientOverlayRoot() -> AnyView {
        services.wrapWithEnvironment(
            WebTransientOverlayView(),
            window: hostWindow,
            cornerRadius: currentCornerRadius
        )
    }

    private func buildAgentCursorRoot(tabID: UUID?) -> AnyView {
        let content: AnyView = if let tabID {
            AnyView(AgentCursorOverlay(tabID: tabID))
        } else {
            AnyView(EmptyView())
        }
        return services.wrapWithEnvironment(
            content,
            window: hostWindow,
            cornerRadius: currentCornerRadius
        )
    }

    // MARK: - Combine Bindings

    private func bindState() {
        services.tabManager.$activeTab
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tab in
                self?.handleActiveTabChange(tab)
            }
            .store(in: &cancellables)

        services.appState.$isURLBarEditing
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.layoutSubviews()
            }
            .store(in: &cancellables)

        services.appState.$showFinderIn
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncWebTransientOverlayVisibility()
            }
            .store(in: &cancellables)

        services.appState.$isFullscreen
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncChromeLayoutAndCorners()
            }
            .store(in: &cancellables)

        services.toolbarManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncChromeLayoutAndCorners()
            }
            .store(in: &cancellables)

        services.sidebarManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncChromeLayoutAndCorners()
            }
            .store(in: &cancellables)

        AgentActivityTracker.shared.$activeTabIDs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncAgentVisualOverlays()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(
            SettingsStore.shared.$agentInterfaceEnabled.removeDuplicates(),
            SettingsStore.shared.$agentEdgeGlowEnabled.removeDuplicates()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _ in
            self?.syncAgentVisualOverlays()
        }
        .store(in: &cancellables)
    }

    private func handleActiveTabChange(_ tab: Tab?) {
        guard observedTab !== tab else {
            syncActivePage()
            return
        }
        observedTab = tab
        activeTabCancellables.removeAll()

        if let tab {
            if !tab.isWebViewReady {
                tab.restoreTransientState(
                    historyManager: services.historyManager,
                    downloadManager: services.downloadManager,
                    tabManager: services.tabManager,
                    isPrivate: services.privacyMode.isPrivate
                )
            }

            Publishers.CombineLatest(
                tab.webViewReadyPublisher,
                tab.$hasNavigationError.removeDuplicates()
            )
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in
                self?.syncActivePage()
            }
            .store(in: &activeTabCancellables)

            Publishers.CombineLatest(
                tab.$passwordOverlayState.map { $0 != nil }.removeDuplicates(),
                tab.$passwordTriggerOverlayState.map { $0 != nil }.removeDuplicates()
            )
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in
                self?.syncWebTransientOverlayVisibility()
            }
            .store(in: &activeTabCancellables)

            tab.hoverState.$hoveredLinkURL
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] url in
                    self?.linkPreviewView.update(text: url)
                }
                .store(in: &activeTabCancellables)

            linkPreviewView.update(text: tab.hoverState.hoveredLinkURL)
        } else {
            linkPreviewView.update(text: nil)
        }

        syncAll()
    }

    // MARK: - Synchronization

    private func syncAll() {
        syncActivePage()
        syncAgentVisualOverlays()
        syncChromeLayoutAndCorners()
    }

    private func syncActivePage() {
        let activeTab = services.tabManager.activeTab
        let hasActiveTab = activeTab != nil

        homeHostingView.isHidden = hasActiveTab
        webViewportView.isHidden = !hasActiveTab

        if let tab = activeTab, tab.isWebViewReady, !tab.hasNavigationError, let page = tab.browserPage {
            pageHostView.host(page: page)
            pageHostView.isHidden = false
        } else {
            pageHostView.isHidden = true
        }

        syncWebTransientOverlayVisibility()
        syncURLBarVisibility()
        layoutSubviews()
    }

    private func syncWebTransientOverlayVisibility() {
        guard let tab = services.tabManager.activeTab else {
            transientOverlayHostingView.isHidden = true
            return
        }
        let needsOverlay = !tab.isWebViewReady
            || tab.hasNavigationError
            || tab.browserPage == nil
            || tab.passwordTriggerOverlayState != nil
            || tab.passwordOverlayState != nil
            || services.appState.showFinderIn == tab.id

        transientOverlayHostingView.isHidden = !needsOverlay
    }

    private func syncURLBarVisibility() {
        let shouldShow = services.tabManager.activeTab != nil && !services.toolbarManager.isToolbarHidden
        urlBarHostingView.isHidden = !shouldShow
    }

    private func syncAgentVisualOverlays() {
        let activeTabID = services.tabManager.activeTab?.id
        let settings = SettingsStore.shared
        let isAgentActive = activeTabID.map { AgentActivityTracker.shared.isTabActive($0) } ?? false

        let showGlow = settings.agentInterfaceEnabled && settings.agentEdgeGlowEnabled && isAgentActive
        if showGlow != lastEdgeGlowVisible {
            lastEdgeGlowVisible = showGlow
            if showGlow {
                agentEdgeGlowView.isHidden = false
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    agentEdgeGlowView.animator().alphaValue = 1
                }
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    agentEdgeGlowView.animator().alphaValue = 0
                }, completionHandler: { [weak self] in
                    guard let self, !self.lastEdgeGlowVisible else { return }
                    self.agentEdgeGlowView.isHidden = true
                })
            }
        }

        let showCursor = settings.agentInterfaceEnabled && isAgentActive
        if showCursor {
            if lastAgentCursorTabID != activeTabID {
                lastAgentCursorTabID = activeTabID
                agentCursorHostingView.rootView = buildAgentCursorRoot(tabID: activeTabID)
            }
            agentCursorHostingView.isHidden = false
        } else {
            agentCursorHostingView.isHidden = true
        }
    }

    private func syncChromeLayoutAndCorners() {
        let isCompleteFullscreen = services.appState.isFullscreen && services.sidebarManager.isSidebarHidden
        let baseCornerRadius: CGFloat = if #available(macOS 26, *) { 13 } else { 6 }
        let radius: CGFloat = isCompleteFullscreen ? 0 : baseCornerRadius

        if currentCornerRadius != radius {
            currentCornerRadius = radius
            homeHostingView.rootView = buildHomeRoot()
            urlBarHostingView.rootView = buildURLBarRoot()
        }

        let roundTopCorners = services.toolbarManager.isToolbarHidden
        // cardClipView already clips all 4 continuous corners; avoid a redundant nested masksToBounds over WKWebView.
        pageHostView.updateCornerMask(radius: 0, roundTopCorners: roundTopCorners)
        agentEdgeGlowView.updateCornerMask(radius: radius, roundTopCorners: roundTopCorners)

        if let clipLayer = cardClipView.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            clipLayer.cornerRadius = radius
            clipLayer.masksToBounds = radius > 0
            CATransaction.commit()
        }

        syncURLBarVisibility()
        layoutSubviews()
        onCardGeometryDidChange?()
    }

    // MARK: - Layout & Appearance

    private func applyAppearanceColors() {
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bgColor = isDark
            ? NSColor(srgbRed: 15.0 / 255.0, green: 14.0 / 255.0, blue: 14.0 / 255.0, alpha: 1.0)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        cardClipView.layer?.backgroundColor = bgColor.cgColor
        pageHostView.updateAppearance(isDark: isDark)
    }

    private func layoutSubviews() {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        let isCompleteFullscreen = services.appState.isFullscreen && services.sidebarManager.isSidebarHidden
        let sidebar = services.sidebarManager
        let topPad: CGFloat = isCompleteFullscreen ? 0 : 6
        let bottomPad: CGFloat = isCompleteFullscreen ? 0 : 6
        let leadingPad: CGFloat = isCompleteFullscreen
            ? 0
            : ((sidebar.sidebarPosition != .primary || sidebar.isSidebarHidden) ? 6 : 0)
        let trailingPad: CGFloat = isCompleteFullscreen
            ? 0
            : ((sidebar.sidebarPosition != .secondary || sidebar.isSidebarHidden) ? 6 : 0)

        let cardFrame = NSRect(
            x: leadingPad,
            y: bottomPad,
            width: max(0, bounds.width - leadingPad - trailingPad),
            height: max(0, bounds.height - topPad - bottomPad)
        )
        let cardFrameChanged = cardClipView.frame != cardFrame
        if cardFrameChanged {
            cardClipView.frame = cardFrame
        }
        let cardBounds = cardClipView.bounds
        if homeHostingView.frame != cardBounds {
            homeHostingView.frame = cardBounds
        }

        let showToolbar = !urlBarHostingView.isHidden
        let effectiveBarHeight: CGFloat = showToolbar ? urlBarHeight : 0

        if showToolbar {
            let targetBarFrame = services.appState.isURLBarEditing
                ? cardBounds
                : NSRect(
                    x: 0,
                    y: max(0, cardBounds.height - effectiveBarHeight),
                    width: cardBounds.width,
                    height: effectiveBarHeight
                )
            if urlBarHostingView.frame != targetBarFrame {
                urlBarHostingView.frame = targetBarFrame
            }
        }

        let webFrame = NSRect(
            x: 0,
            y: 0,
            width: cardBounds.width,
            height: max(0, cardBounds.height - effectiveBarHeight)
        )
        if webViewportView.frame != webFrame {
            webViewportView.frame = webFrame
        }
        let webBounds = webViewportView.bounds

        if pageHostView.frame != webBounds {
            pageHostView.frame = webBounds
        }
        if agentEdgeGlowView.frame != webBounds {
            agentEdgeGlowView.frame = webBounds
        }
        if agentCursorHostingView.frame != webBounds {
            agentCursorHostingView.frame = webBounds
        }
        if transientOverlayHostingView.frame != webBounds {
            transientOverlayHostingView.frame = webBounds
        }

        let previewWidth = min(480, max(120, webBounds.width - 16))
        let previewFrame = NSRect(x: 8, y: 8, width: previewWidth, height: 34)
        if linkPreviewView.frame != previewFrame {
            linkPreviewView.frame = previewFrame
        }

        if cardFrameChanged {
            onCardGeometryDidChange?()
        }
    }

    // MARK: - Mouse Event Monitoring (Middle-Click, Back/Forward, Agent Idle Dismiss)

    private func startMouseEventMonitoring() {
        mouseEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated {
                self.handleMouseEvent(event)
            }
        }
    }

    private func handleMouseEvent(_ event: NSEvent) -> NSEvent? {
        guard let activeTab = services.tabManager.activeTab,
              let page = activeTab.browserPage
        else {
            return event
        }
        let contentView = page.contentView

        if event.type == .leftMouseDown {
            if AgentActivityTracker.shared.hasAnyActiveVisualTab,
               isEventInContentView(event, contentView: contentView)
            {
                AgentActivityTracker.shared.dismissIdleVisualState(for: activeTab.id)
            }
            return event
        }

        guard isEventInContentView(event, contentView: contentView) else {
            return event
        }

        switch event.buttonNumber {
        case 2:
            handleMiddleClick(at: event.locationInWindow, contentView: contentView, page: page)
            return nil
        case 3:
            if page.canGoBack {
                DispatchQueue.main.async { page.goBack() }
            }
            return nil
        case 4:
            if page.canGoForward {
                DispatchQueue.main.async { page.goForward() }
            }
            return nil
        default:
            return event
        }
    }

    private func handleMiddleClick(at location: NSPoint, contentView: NSView, page: BrowserPage) {
        let locationInContentView = contentView.convert(location, from: nil)
        guard locationInContentView.x.isFinite,
              locationInContentView.y.isFinite,
              locationInContentView.x >= 0,
              locationInContentView.y >= 0
        else {
            return
        }

        let yFromTop = contentView.isFlipped
            ? locationInContentView.y
            : (contentView.bounds.height - locationInContentView.y)
        let zoom = max(page.pageZoom, 0.01)
        let cssX = locationInContentView.x / zoom
        let cssY = yFromTop / zoom

        let script = """
        (function() {
            var element = document.elementFromPoint(\(cssX), \(cssY));
            while (element && element.tagName !== 'A') {
                element = element.parentElement;
            }
            return element ? element.href : null;
        })();
        """

        page.evaluateJavaScript(script) { [weak self, weak page] result, error in
            guard error == nil,
                  page != nil,
                  let urlString = result as? String,
                  let url = URL(string: urlString),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            else {
                return
            }

            DispatchQueue.main.async {
                guard let self else { return }
                _ = self.services.tabManager.openTab(
                    url: url,
                    historyManager: self.services.historyManager,
                    focusAfterOpening: false,
                    isPrivate: self.services.privacyMode.isPrivate
                )
            }
        }
    }

    private func isEventInContentView(_ event: NSEvent, contentView: NSView) -> Bool {
        guard let contentWindow = contentView.window,
              event.window === contentWindow,
              !contentView.isHiddenOrHasHiddenAncestor
        else {
            return false
        }
        let locationInContentView = contentView.convert(event.locationInWindow, from: nil)
        return contentView.bounds.contains(locationInContentView)
    }
}

// MARK: - Supporting AppKit Views

private final class ContentPaneRootView: NSView {
    var onLayout: (() -> Void)?
    var onAppearanceChange: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

}

/// Pure CoreAnimation rounded shadow card with explicit `shadowPath` hosted outside
/// `NSSplitView` so its soft drop shadow never gets clipped at the sidebar divider boundary
/// and never forces an offscreen alpha-mask shadow pass on scroll frames.
///
/// The shadow is drawn on a dedicated child `CALayer` (`shadowLayer`) because AppKit owns
/// a layer-backed `NSView`'s backing `layer.shadow*` properties and resets `shadowOpacity`
/// to `0` whenever `NSView.shadow` is `nil`.
final class CardShadowNSView: NSView {
    let shadowLayer = CALayer()
    private var appliedRadius: CGFloat = -1
    private var appliedBounds: CGRect = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.clear.cgColor

        shadowLayer.masksToBounds = false
        shadowLayer.cornerCurve = .continuous
        layer?.addSublayer(shadowLayer)
        applyFillColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFillColor()
    }

    func updateShadow(cornerRadius: CGFloat) {
        let radiusChanged = appliedRadius != cornerRadius
        let boundsChanged = appliedBounds != bounds
        guard radiusChanged || boundsChanged else { return }
        appliedRadius = cornerRadius
        appliedBounds = bounds
        applyShadowPath()
    }

    override func layout() {
        super.layout()
        if appliedBounds != bounds {
            appliedBounds = bounds
            applyShadowPath()
        }
    }

    private func applyFillColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fill = isDark
            ? NSColor(srgbRed: 15.0 / 255.0, green: 14.0 / 255.0, blue: 14.0 / 255.0, alpha: 1.0)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        shadowLayer.backgroundColor = fill.cgColor
    }

    private func applyShadowPath() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.frame = bounds
        shadowLayer.cornerRadius = appliedRadius
        if appliedRadius > 0, bounds.width > 0, bounds.height > 0 {
            shadowLayer.shadowColor = NSColor.black.cgColor
            shadowLayer.shadowOpacity = 0.15
            // Verified pixel-for-pixel against SwiftUI `.shadow(color: .black.opacity(0.15), radius: r, x: 0, y: 2)`.
            shadowLayer.shadowRadius = appliedRadius
            shadowLayer.shadowOffset = CGSize(width: 0, height: -2)
            shadowLayer.shadowPath = CGPath(
                roundedRect: bounds,
                cornerWidth: appliedRadius,
                cornerHeight: appliedRadius,
                transform: nil
            )
        } else {
            shadowLayer.shadowOpacity = 0
            shadowLayer.shadowPath = nil
        }
        CATransaction.commit()
    }
}

// MARK: - Isolated SwiftUI Panes (URLBar & Transient Web Overlays)

private struct URLBarPaneContainerView: View {
    @EnvironmentObject private var tabManager: TabManager

    var body: some View {
        if let tab = tabManager.activeTab {
            ActiveTabURLBarContainer(tab: tab)
        }
    }
}

/// Observes `tab` strictly inside the isolated URLBar `NSHostingView` so website theme-color
/// updates (`backgroundColor` / `colorUpdated`) tint the URLBar live without touching `WKWebView`.
private struct ActiveTabURLBarContainer: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var tab: Tab

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            URLBar(
                onSidebarToggle: {
                    NotificationCenter.default.post(
                        name: .toggleSidebar,
                        object: nil
                    )
                }
            )
            .zIndex(1)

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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.18), value: appState.isURLBarEditing)
    }
}

/// Only visible when showing `StatusPageView`, initial loading spinner, `FindView`,
/// or Password Autofill popovers. Hidden (`isHidden = true`) during normal browsing.
private struct WebTransientOverlayView: View {
    @EnvironmentObject private var tabManager: TabManager

    var body: some View {
        if let tab = tabManager.activeTab {
            ActiveTabTransientOverlay(tab: tab)
        }
    }
}

private struct ActiveTabTransientOverlay: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var appState: AppState
    @ObservedObject var tab: Tab

    var body: some View {
        ZStack {
            if !tab.isWebViewReady || tab.browserPage == nil {
                ZStack {
                    Rectangle().fill(theme.background)
                    ProgressView().frame(width: 32, height: 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if tab.hasNavigationError, let error = tab.navigationError {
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
                Color.clear
                    .allowsHitTesting(false)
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
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
