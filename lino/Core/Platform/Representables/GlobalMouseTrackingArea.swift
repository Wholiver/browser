import SwiftUI

enum TrackingEdge {
    case left
    case right
    case top
    case bottom
}

struct GlobalMouseTrackingArea: NSViewRepresentable {
    @Binding var mouseEntered: Bool
    let edge: TrackingEdge
    let padding: CGFloat
    let slack: CGFloat

    init(
        mouseEntered: Binding<Bool>,
        edge: TrackingEdge,
        padding: CGFloat = 40,
        slack: CGFloat = 8
    ) {
        self._mouseEntered = mouseEntered
        self.edge = edge
        self.padding = padding
        self.slack = slack
    }

    func makeNSView(context: Context) -> NSView {
        let view = GlobalTrackingStrip(edge: edge, padding: padding, slack: slack)

        view.onHoverChange = { hovering in
            self.mouseEntered = hovering
        }

        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let strip = nsView as? GlobalTrackingStrip {
            strip.edge = edge
            strip.padding = padding
            strip.slack = slack
            strip.onHoverChange = { hovering in
                self.mouseEntered = hovering
            }
            if mouseEntered {
                strip.armMonitoringIfActive()
            }
        }
    }
}

private final class GlobalTrackingStrip: NSView {
    var edge: TrackingEdge
    var padding: CGFloat
    var slack: CGFloat

    #if DEBUG
        private var debugWindow: NSWindow?
        func showDebugOverlay(for screenRect: NSRect) {
            debugWindow?.orderOut(nil)
            debugWindow = nil

            let win = NSWindow(
                contentRect: screenRect,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.level = .statusBar

            let overlay = NSView(frame: win.contentView!.bounds)
            overlay.wantsLayer = true
            overlay.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.2).cgColor
            overlay.layer?.borderColor = NSColor.systemBlue.cgColor
            overlay.layer?.borderWidth = 2
            win.contentView?.addSubview(overlay)

            win.orderFrontRegardless()
            debugWindow = win
        }
    #endif

    var onHoverChange: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?
    private var armedMonitor: Any?
    private var isInside = false

    init(edge: TrackingEdge, padding: CGFloat = 40, slack: CGFloat = 8) {
        self.edge = edge
        self.padding = padding
        self.slack = slack
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Hover is delivered via NSTrackingArea; never steal clicks or file drops
        // from WKWebView / sidebar chrome beneath this strip.
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        setHoverState(true)
        startArmedMonitoring()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        evaluateArmedHover()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopArmedMonitoring(resetHover: true) }
        super.viewWillMove(toWindow: newWindow)
    }

    deinit {
        stopArmedMonitoring(resetHover: false)
    }

    private func setHoverState(_ inside: Bool) {
        guard inside != isInside else { return }
        isInside = inside
        onHoverChange?(inside)
    }

    func armMonitoringIfActive() {
        isInside = true
        startArmedMonitoring()
    }

    private func startArmedMonitoring() {
        guard armedMonitor == nil else { return }
        armedMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.evaluateArmedHover()
            return event
        }
    }

    private func stopArmedMonitoring(resetHover: Bool) {
        if let monitor = armedMonitor {
            NSEvent.removeMonitor(monitor)
            armedMonitor = nil
        }
        if resetHover {
            setHoverState(false)
        }
    }

    private func evaluateArmedHover() {
        guard let window else {
            stopArmedMonitoring(resetHover: true)
            return
        }

        let mouse = NSEvent.mouseLocation
        let screenRect = window.convertToScreen(convert(bounds, to: nil))
        let basePadding = padding
        let offset: CGFloat = -1

        let band = switch edge {
        case .left:
            NSRect(
                x: screenRect.minX - offset - basePadding,
                y: screenRect.minY - slack,
                width: basePadding,
                height: screenRect.height + 2 * slack
            )
        case .right:
            NSRect(
                x: screenRect.maxX + offset,
                y: screenRect.minY - slack,
                width: basePadding,
                height: screenRect.height + 2 * slack
            )
        case .top:
            NSRect(
                x: screenRect.minX - slack,
                y: screenRect.maxY + offset,
                width: screenRect.width + 2 * slack,
                height: basePadding
            )
        case .bottom:
            NSRect(
                x: screenRect.minX - slack,
                y: screenRect.minY - offset - basePadding,
                width: screenRect.width + 2 * slack,
                height: basePadding
            )
        }

        let effective = screenRect.contains(mouse) || band.contains(mouse)
        if !effective {
            stopArmedMonitoring(resetHover: true)
        } else {
            setHoverState(true)
        }
    }
}
