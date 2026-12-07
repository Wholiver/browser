import AppKit
import SwiftUI

final class BrowserPageHostView: NSView {
    private(set) weak var hostedContentView: NSView?
    private weak var hostedPage: BrowserPage?
    private var mountedPagesByViewID: [ObjectIdentifier: WeakBrowserPage] = [:]
    private var appliedCornerRadius: CGFloat = 0
    private var appliedMaskedCorners: CACornerMask = [
        .layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner
    ]

    private final class WeakBrowserPage {
        weak var value: BrowserPage?
        init(_ value: BrowserPage) { self.value = value }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizesSubviews = true
    }

    func updateCornerMask(radius: CGFloat, roundTopCorners: Bool) {
        let corners: CACornerMask = roundTopCorners
            ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        guard appliedCornerRadius != radius || appliedMaskedCorners != corners else { return }
        appliedCornerRadius = radius
        appliedMaskedCorners = corners
        guard let layer else { return }
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.maskedCorners = corners
        layer.masksToBounds = radius > 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func host(page newPage: BrowserPage?, keepPreviousCompositing: Bool = false) {
        if let newPage {
            mountedPagesByViewID[ObjectIdentifier(newPage.contentView)] = WeakBrowserPage(newPage)
        }
        let previousPage = hostedPage
        host(contentView: newPage?.contentView)
        if let previousPage, previousPage !== newPage, !keepPreviousCompositing {
            previousPage.setHidden(true)
        }
        if let newPage {
            newPage.setHidden(false)
        }
        hostedPage = newPage
        pruneDeadPages()
    }

    func host(contentView newContentView: NSView?) {
        let previousContentView = hostedContentView
        let isSameContentView = previousContentView === newContentView

        if isSameContentView, newContentView?.superview === self, newContentView?.isHidden == false {
            return
        }

        let shouldRestoreFirstResponder = shouldTransferFirstResponder(from: previousContentView)

        if let previousContentView, previousContentView !== newContentView {
            // Keep sibling tab views mounted in the same NSWindow and toggle `isHidden` instead of
            // `removeFromSuperview()`, preventing Chromium RenderWidgetHostViewCocoa compositor loss,
            // #1E1E1E black screens, and resize/reparent jumps on tab switches.
            previousContentView.isHidden = true
        }

        guard let newContentView else {
            if let previousContentView {
                previousContentView.isHidden = true
            }
            hostedContentView = nil
            hostedPage = nil
            refreshHostingLayout()
            return
        }

        configure(contentView: newContentView)

        if let previousHost = newContentView.superview as? BrowserPageHostView,
           previousHost !== self
        {
            previousHost.releaseHostedContentView(newContentView)
        }

        if newContentView.superview !== self {
            if newContentView.superview != nil {
                newContentView.removeFromSuperview()
            }
            addSubview(newContentView)
        }

        if bounds.width > 0, bounds.height > 0, newContentView.frame != bounds {
            newContentView.frame = bounds
        }
        newContentView.isHidden = false
        hostedContentView = newContentView

        needsLayout = true
        newContentView.needsLayout = true

        if shouldRestoreFirstResponder {
            window?.makeFirstResponder(newContentView)
        }
    }

    func detach(contentView: NSView) {
        let id = ObjectIdentifier(contentView)
        mountedPagesByViewID.removeValue(forKey: id)
        if hostedContentView === contentView {
            hostedContentView = nil
            hostedPage = nil
        }
        if contentView.superview === self {
            contentView.removeFromSuperview()
        }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        // Only resize the visible active view immediately; hidden sibling views resize when activated
        if let active = hostedContentView, active.frame != bounds {
            active.frame = bounds
        }
    }

    private func pruneDeadPages() {
        mountedPagesByViewID = mountedPagesByViewID.filter { _, weakPage in
            weakPage.value != nil
        }
    }

    private func configure(contentView: NSView) {
        contentView.wantsLayer = true
        contentView.autoresizingMask = [.width, .height]
        contentView.layer?.isOpaque = true
    }

    private func releaseHostedContentView(_ contentView: NSView) {
        let id = ObjectIdentifier(contentView)
        mountedPagesByViewID.removeValue(forKey: id)
        if contentView.superview === self {
            contentView.removeFromSuperview()
        }
        if hostedContentView === contentView {
            hostedContentView = nil
            hostedPage = nil
            refreshHostingLayout()
        }
    }

    private func refreshHostingLayout() {
        needsLayout = true
        needsDisplay = true
    }

    private func shouldTransferFirstResponder(from previousContentView: NSView?) -> Bool {
        guard let previousContentView,
              let firstResponder = window?.firstResponder as? NSView
        else {
            return false
        }

        return firstResponder === previousContentView || firstResponder.isDescendant(of: previousContentView)
    }
}

struct BrowserPageView: NSViewRepresentable {
    let page: BrowserPage
    var cornerRadius: CGFloat = 0
    var roundTopCorners: Bool = true
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var historyManager: HistoryManager
    @EnvironmentObject var privacyMode: PrivacyMode

    func makeCoordinator() -> Coordinator {
        Coordinator(
            tabManager: tabManager,
            historyManager: historyManager,
            privacyMode: privacyMode
        )
    }

    func makeNSView(context: Context) -> BrowserPageHostView {
        let hostView = BrowserPageHostView(frame: .zero)
        let contentView = page.contentView
        context.coordinator.update(page: page, contentView: contentView)
        hostView.updateCornerMask(radius: cornerRadius, roundTopCorners: roundTopCorners)
        hostView.host(page: page)
        return hostView
    }

    func updateNSView(_ nsView: BrowserPageHostView, context: Context) {
        let contentView = page.contentView
        context.coordinator.update(page: page, contentView: contentView)
        nsView.updateCornerMask(radius: cornerRadius, roundTopCorners: roundTopCorners)
        nsView.host(page: page)
    }

    final class Coordinator: NSObject {
        weak var tabManager: TabManager?
        weak var historyManager: HistoryManager?
        weak var privacyMode: PrivacyMode?
        private weak var page: BrowserPage?
        private var mouseEventMonitor: Any?
        private weak var contentView: NSView?

        init(
            tabManager: TabManager?,
            historyManager: HistoryManager?,
            privacyMode: PrivacyMode
        ) {
            self.tabManager = tabManager
            self.historyManager = historyManager
            self.privacyMode = privacyMode
            super.init()
            startMouseEventMonitoring()
        }

        deinit {
            if let monitor = mouseEventMonitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        func update(page: BrowserPage, contentView: NSView) {
            self.page = page
            self.contentView = contentView
        }

        private func startMouseEventMonitoring() {
            mouseEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown]) { [weak self] event in
                guard let self,
                      let page = self.page,
                      let contentView = self.contentView,
                      self.isEventInContentView(event, contentView: contentView)
                else {
                    return event
                }

                switch event.buttonNumber {
                case 2:
                    self.handleMiddleClick(at: event.locationInWindow, contentView: contentView, page: page)
                    return nil
                case 3:
                    if page.canGoBack {
                        DispatchQueue.main.async {
                            page.goBack()
                        }
                    }
                    return nil
                case 4:
                    if page.canGoForward {
                        DispatchQueue.main.async {
                            page.goForward()
                        }
                    }
                    return nil
                default:
                    return event
                }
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
                      let tabManager = self?.tabManager,
                      let historyManager = self?.historyManager,
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "")
                else {
                    return
                }

                DispatchQueue.main.async {
                    _ = tabManager.openTab(
                        url: url,
                        historyManager: historyManager,
                        focusAfterOpening: false,
                        isPrivate: self?.privacyMode?.isPrivate ?? false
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
            let locationInWindow = event.locationInWindow
            let locationInContentView = contentView.convert(locationInWindow, from: nil)
            return contentView.bounds.contains(locationInContentView)
        }
    }
}

/// Keeps background video-playing WebViews attached to the window hierarchy so WebKit
/// continues compositing video frames for cross-tab PiP without intercepting input or layout.
final class BackgroundMediaHostView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizesSubviews = true
        alphaValue = 0.001
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func sync(contentViews: [NSView]) {
        let desired = Set(contentViews.map { ObjectIdentifier($0) })

        for subview in subviews where !desired.contains(ObjectIdentifier(subview)) {
            subview.removeFromSuperview()
        }

        for contentView in contentViews {
            // Never steal a view currently hosted by an active BrowserPageHostView
            if contentView.superview is BrowserPageHostView {
                continue
            }
            contentView.wantsLayer = true
            contentView.autoresizingMask = [.width, .height]
            if contentView.superview !== self {
                if contentView.superview != nil {
                    contentView.removeFromSuperview()
                }
                addSubview(contentView)
            }
            if contentView.frame != bounds {
                contentView.frame = bounds
            }
        }
    }

    override func layout() {
        super.layout()
        for subview in subviews where subview.frame != bounds {
            subview.frame = bounds
        }
    }
}

struct BackgroundMediaHostRepresentable: NSViewRepresentable {
    let contentViews: [NSView]

    func makeNSView(context: Context) -> BackgroundMediaHostView {
        let view = BackgroundMediaHostView(frame: .zero)
        view.sync(contentViews: contentViews)
        return view
    }

    func updateNSView(_ nsView: BackgroundMediaHostView, context: Context) {
        nsView.sync(contentViews: contentViews)
    }
}
