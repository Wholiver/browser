import AppKit
import WebKit

/// Transparent window overlay that captures Finder → page file drops.
///
/// Pattern (cmux `FileDropOverlayView` / SkimDown `DragOverlayView`):
/// - `hitTest` always returns `nil` so clicks, scrolls, and cursor rects fall through.
/// - `registerForDraggedTypes` + top Z-order make AppKit deliver the drag lifecycle here
///   (DnD routing uses registered types, not hitTest).
/// - Forward `draggingEntered/Updated/…` to the `WKWebView` under the cursor so HTML5
///   `dragenter` / `drop` fire on the page.
///
/// This replaces the fragile PassThrough pasteboard / session bypass that was blocking
/// overlay buttons after stale `.drag` pasteboard data.
@MainActor
final class FileDropOverlayView: NSView {
    private weak var activeWebView: WKWebView?
    private weak var preparedWebView: WKWebView?

    private static let fileTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        NSPasteboard.PasteboardType("public.file-url"),
        NSPasteboard.PasteboardType("NSFilenamesPboardType"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type"),
        NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-name"),
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        registerForDraggedTypes(Self.fileTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }

    /// Clicks / scrolls must never land here — only registered drag types.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateDragTarget(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateDragTarget(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        exitActiveWebView(sender)
        preparedWebView = nil
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let webView = activeWebView ?? webViewUnderPoint(sender.draggingLocation)
        guard let webView else {
            preparedWebView = nil
            exitActiveWebView(sender)
            return false
        }
        if activeWebView !== webView {
            exitActiveWebView(sender)
        }
        let accepted = webView.prepareForDragOperation(sender)
        preparedWebView = accepted ? webView : nil
        return accepted
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let webView = preparedWebView ?? activeWebView ?? webViewUnderPoint(sender.draggingLocation)
        guard let webView else {
            preparedWebView = nil
            exitActiveWebView(sender)
            return false
        }
        let handled = webView.performDragOperation(sender)
        if !handled {
            preparedWebView = nil
            activeWebView = nil
        }
        return handled
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        defer {
            preparedWebView = nil
            activeWebView = nil
        }
        if let webView = preparedWebView ?? activeWebView {
            webView.concludeDragOperation(sender)
        }
    }

    // MARK: - Routing

    private func updateDragTarget(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let webView = webViewUnderPoint(sender.draggingLocation)
        if let previous = activeWebView, previous !== webView {
            previous.draggingExited(sender)
            activeWebView = nil
        }
        guard let webView else { return [] }
        if activeWebView !== webView {
            activeWebView = webView
            return webView.draggingEntered(sender)
        }
        return webView.draggingUpdated(sender)
    }

    private func exitActiveWebView(_ sender: (any NSDraggingInfo)?) {
        if let previous = activeWebView {
            previous.draggingExited(sender)
            activeWebView = nil
        }
    }

    /// Resolve the page web view under a window-space drag location.
    /// Hides this overlay briefly so `contentView.hitTest` can see chrome / WKWebView
    /// underneath (same approach as cmux).
    func webViewUnderPoint(_ windowPoint: NSPoint) -> WKWebView? {
        guard let window, let contentView = window.contentView else { return nil }
        let wasHidden = isHidden
        isHidden = true
        defer { isHidden = wasHidden }

        let point = contentView.convert(windowPoint, from: nil)
        var current: NSView? = contentView.hitTest(point)
        while let view = current {
            if let webView = view as? WKWebView, !webView.isHidden, webView.window != nil {
                return webView
            }
            current = view.superview
        }
        return nil
    }
}
