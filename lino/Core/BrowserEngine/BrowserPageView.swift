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
    private var currentIsDarkAppearance: Bool?

    private final class WeakBrowserPage {
        weak var value: BrowserPage?
        init(_ value: BrowserPage) { self.value = value }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Disable automatic subview resizing so window/sidebar resizes only relayout the active visible WKWebView.
        autoresizesSubviews = false
    }

    func updateAppearance(isDark: Bool) {
        currentIsDarkAppearance = isDark
        for weakPage in mountedPagesByViewID.values {
            weakPage.value?.applyUnderPageBackgroundColor(isDark: isDark)
        }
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
            if let currentIsDarkAppearance {
                newPage.applyUnderPageBackgroundColor(isDark: currentIsDarkAppearance)
            }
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
        contentView.autoresizingMask = []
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

/// Keeps background video-playing WebViews attached to the window hierarchy so WebKit
/// continues compositing video frames for cross-tab PiP without intercepting input or layout.
final class BackgroundMediaHostView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizesSubviews = true
        alphaValue = 0.001
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {}

    func sync(contentViews: [NSView]) {
        isHidden = contentViews.isEmpty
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
