import AppKit
import QuartzCore
import SwiftUI

struct LinkPreview: View {
    let text: String?

    init(text: String?) {
        self.text = text
    }

    var body: some View {
        LinkPreviewPillRepresentable(text: text)
            .frame(maxWidth: 480, maxHeight: 34, alignment: .bottomLeading)
            .allowsHitTesting(false)
            .padding(.bottom, 8)
            .padding(.leading, 8)
    }
}

private struct LinkPreviewPillRepresentable: NSViewRepresentable {
    let text: String?

    func makeNSView(context: Context) -> LinkPreviewPillNSView {
        let view = LinkPreviewPillNSView()
        view.update(text: text)
        return view
    }

    func updateNSView(_ nsView: LinkPreviewPillNSView, context: Context) {
        nsView.update(text: text)
    }
}

/// Pure CoreAnimation bottom-leading URL preview pill that never covers the WKWebView,
/// never intercepts hit testing, never owns child NSViews/NSTextFields, and never invalidates
/// SwiftUI layout or NSWindow cursor rects (preventing arrow/pointing-hand cursor flicker).
final class LinkPreviewPillNSView: NSView {
    let pillLayer = CALayer()
    private let textLayer = CATextLayer()
    private let font = NSFont.systemFont(ofSize: 12, weight: .regular)
    private var currentText: String?

    var isShowingPill: Bool {
        currentText != nil && pillLayer.opacity > 0
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {
        // Leave cursor ownership exclusively to WKWebView.
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBackingScale()
    }

    override func layout() {
        super.layout()
        layoutPill()
    }

    func update(text: String?) {
        let normalized = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = (normalized?.isEmpty == false) ? normalized : nil
        guard next != currentText else { return }
        currentText = next

        if let next {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            textLayer.string = next
            layoutPill()
            CATransaction.commit()

            animateOpacity(to: 1.0)
        } else {
            animateOpacity(to: 0.0)
        }
    }

    private func setupLayers() {
        guard let rootLayer = layer else { return }
        rootLayer.masksToBounds = false

        pillLayer.opacity = 0
        pillLayer.cornerCurve = .continuous
        pillLayer.borderWidth = 1
        pillLayer.masksToBounds = true

        textLayer.font = font
        textLayer.fontSize = font.pointSize
        textLayer.truncationMode = .middle
        textLayer.alignmentMode = .left
        textLayer.isWrapped = false

        pillLayer.addSublayer(textLayer)
        rootLayer.addSublayer(pillLayer)
        updateBackingScale()
        applyColors()
    }

    private func updateBackingScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.contentsScale = scale
        textLayer.contentsScale = scale
        CATransaction.commit()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pillLayer.backgroundColor = NSColor.windowBackgroundColor.cgColor
            pillLayer.borderColor = NSColor.separatorColor.cgColor
            textLayer.foregroundColor = NSColor.labelColor.cgColor
            CATransaction.commit()
        }
    }

    private func animateOpacity(to target: Float) {
        let fromValue = (pillLayer.presentation()?.opacity ?? pillLayer.opacity)
        pillLayer.removeAnimation(forKey: "linoPillOpacity")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.opacity = target
        CATransaction.commit()

        guard fromValue != target else { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = fromValue
        anim.toValue = target
        anim.duration = 0.08
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        pillLayer.add(anim, forKey: "linoPillOpacity")
    }

    private func layoutPill() {
        guard let text = currentText, !text.isEmpty else { return }
        let horizontalPadding: CGFloat = 10
        let verticalPadding: CGFloat = 5
        let maxContainerWidth = bounds.width > 0 ? bounds.width : 480
        let maxTextWidth = max(40, maxContainerWidth - horizontalPadding * 2)
        let measured = (text as NSString).size(withAttributes: [.font: font])
        let textWidth = min(ceil(measured.width) + 2, maxTextWidth)
        let textHeight = ceil(measured.height)
        let pillWidth = textWidth + horizontalPadding * 2
        let pillHeight = textHeight + verticalPadding * 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.frame = CGRect(x: 0, y: 0, width: pillWidth, height: pillHeight)
        pillLayer.cornerRadius = pillHeight * 0.5
        textLayer.frame = CGRect(x: horizontalPadding, y: verticalPadding, width: textWidth, height: textHeight)
        CATransaction.commit()
    }
}
