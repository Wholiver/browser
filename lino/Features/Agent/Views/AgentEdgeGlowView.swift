import AppKit
import QuartzCore
import SwiftUI

/// Isolated SwiftUI overlay that observes `AgentActivityTracker` and `SettingsStore`
/// without invalidating `BrowserWebContentView` or `BrowserPageView`.
struct AgentEdgeGlowOverlay: View {
    let tabID: UUID
    let cornerRadius: CGFloat
    let roundTopCorners: Bool

    @ObservedObject private var agentTracker = AgentActivityTracker.shared
    @ObservedObject private var settings = SettingsStore.shared

    private var shouldShow: Bool {
        settings.agentInterfaceEnabled
            && settings.agentEdgeGlowEnabled
            && agentTracker.isTabActive(tabID)
    }

    var body: some View {
        ZStack {
            if shouldShow {
                AgentEdgeGlowRepresentable(
                    cornerRadius: cornerRadius,
                    roundTopCorners: roundTopCorners
                )
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.25), value: shouldShow)
    }
}

private struct AgentEdgeGlowRepresentable: NSViewRepresentable {
    let cornerRadius: CGFloat
    let roundTopCorners: Bool

    func makeNSView(context: Context) -> AgentEdgeGlowNSView {
        let view = AgentEdgeGlowNSView()
        view.updateCornerMask(radius: cornerRadius, roundTopCorners: roundTopCorners)
        return view
    }

    func updateNSView(_ nsView: AgentEdgeGlowNSView, context: Context) {
        nsView.updateCornerMask(radius: cornerRadius, roundTopCorners: roundTopCorners)
    }
}

/// Pure CoreAnimation edge-glow overlay using a small pre-rendered 9-slice `CGImage`
/// and WindowServer-composited opacity breathing for minimal CPU/GPU usage.
final class AgentEdgeGlowNSView: NSView {
    private let primaryLayer = CALayer()
    private let secondaryLayer = CALayer()
    private var appliedCornerRadius: CGFloat = -1
    private var appliedRoundTopCorners: Bool = false
    private var reduceMotionObserver: NSObjectProtocol?

    private var hasPopulatedTextures = false

    private static let textureSize = 192
    private static let borderPixels = 48

    private static let contentsCenterRect: CGRect = {
        let inset = CGFloat(borderPixels) / CGFloat(textureSize)
        let center = CGFloat(textureSize - borderPixels * 2) / CGFloat(textureSize)
        return CGRect(x: inset, y: inset, width: center, height: center)
    }()

    private static var cachedPrimaryGlowImage: CGImage?
    private static var cachedSecondaryGlowImage: CGImage?

    private static func primaryGlowImage() -> CGImage? {
        if let cached = cachedPrimaryGlowImage { return cached }
        let generated = makeEdgeGlowImage(phaseOffset: 0.0)
        cachedPrimaryGlowImage = generated
        return generated
    }

    private static func secondaryGlowImage() -> CGImage? {
        if let cached = cachedSecondaryGlowImage { return cached }
        let generated = makeEdgeGlowImage(phaseOffset: 0.16)
        cachedSecondaryGlowImage = generated
        return generated
    }

    override var isHidden: Bool {
        didSet {
            if oldValue != isHidden {
                syncAnimations()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        setupLayer()
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncAnimations()
        }
    }

    deinit {
        if let observer = reduceMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {}

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        primaryLayer.frame = bounds
        secondaryLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncAnimations()
    }

    func updateCornerMask(radius: CGFloat, roundTopCorners: Bool) {
        guard appliedCornerRadius != radius || appliedRoundTopCorners != roundTopCorners else { return }
        appliedCornerRadius = radius
        appliedRoundTopCorners = roundTopCorners

        let corners: CACornerMask = roundTopCorners
            ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            : [.layerMinXMinYCorner, .layerMaxXMinYCorner]

        guard let rootLayer = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.cornerRadius = radius
        rootLayer.cornerCurve = .continuous
        rootLayer.maskedCorners = corners
        rootLayer.masksToBounds = radius > 0
        CATransaction.commit()
    }

    private func setupLayer() {
        let rootLayer: CALayer
        if let existing = layer {
            rootLayer = existing
        } else {
            let created = CALayer()
            layer = created
            rootLayer = created
        }

        configureGlowSublayer(primaryLayer, image: nil, opacity: 0.92)
        configureGlowSublayer(secondaryLayer, image: nil, opacity: 0.35)

        rootLayer.addSublayer(primaryLayer)
        rootLayer.addSublayer(secondaryLayer)
    }

    private func ensureGlowTexturesPopulated() {
        guard !hasPopulatedTextures else { return }
        hasPopulatedTextures = true
        primaryLayer.contents = Self.primaryGlowImage()
        secondaryLayer.contents = Self.secondaryGlowImage()
    }

    private func configureGlowSublayer(_ sublayer: CALayer, image: CGImage?, opacity: Float) {
        sublayer.contents = image
        sublayer.contentsScale = 1.0
        sublayer.contentsCenter = Self.contentsCenterRect
        sublayer.contentsGravity = .resize
        sublayer.opacity = opacity
        sublayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull()
        ]
    }

    private func syncAnimations() {
        primaryLayer.removeAnimation(forKey: "agentGlowPulse")
        secondaryLayer.removeAnimation(forKey: "agentGlowShift")

        guard window != nil, !isHidden else { return }
        ensureGlowTexturesPopulated()

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            primaryLayer.opacity = 0.88
            secondaryLayer.opacity = 0.25
            return
        }

        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.72
        pulse.toValue = 0.98
        pulse.duration = 2.6
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        primaryLayer.add(pulse, forKey: "agentGlowPulse")

        let shift = CABasicAnimation(keyPath: "opacity")
        shift.fromValue = 0.12
        shift.toValue = 0.58
        shift.duration = 3.8
        shift.autoreverses = true
        shift.repeatCount = .infinity
        shift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        secondaryLayer.add(shift, forKey: "agentGlowShift")
    }

    // MARK: - Pre-rendered 9-Slice Texture

    private struct RGB {
        let r: Double
        let g: Double
        let b: Double
    }

    /// Generates a small 192x192 RGBA edge-glow texture once, with transparent center
    /// so CoreAnimation can 9-slice stretch it to any viewport size with constant border width.
    private static func makeEdgeGlowImage(phaseOffset: Double) -> CGImage? {
        let size = textureSize
        let border = Double(borderPixels)
        let half = Double(size) * 0.5

        // Perimeter color stops (angle 0 = right, counter-clockwise in CGImage coordinates):
        // Right: Rose/Coral -> Top-Right: Magenta -> Top: Violet -> Top-Left: Indigo/Blue
        // -> Left: Royal Blue -> Bottom-Left: Blue/Amber -> Bottom: Warm Amber -> Bottom-Right: Coral
        let palette: [RGB] = [
            RGB(r: 0.95, g: 0.28, b: 0.45), // Right: Rose/Coral
            RGB(r: 0.85, g: 0.27, b: 0.88), // Top-Right: Magenta
            RGB(r: 0.49, g: 0.32, b: 0.96), // Top: Violet
            RGB(r: 0.26, g: 0.44, b: 0.97), // Top-Left: Indigo-Blue
            RGB(r: 0.23, g: 0.51, b: 0.96), // Left: Royal Blue
            RGB(r: 0.96, g: 0.62, b: 0.16), // Bottom: Warm Amber
            RGB(r: 0.98, g: 0.45, b: 0.28)  // Bottom-Right: Warm Coral
        ]

        var pixels = [UInt8](repeating: 0, count: size * size * 4)

        for y in 0..<size {
            let distY = Double(min(y, size - 1 - y))
            for x in 0..<size {
                let distX = Double(min(x, size - 1 - x))
                let edgeDist: Double
                if distX < border && distY < border {
                    // Smooth rounded inner-corner distance so there is no 45-degree diagonal crease.
                    let dxCorner = border - distX
                    let dyCorner = border - distY
                    edgeDist = border - hypot(dxCorner, dyCorner)
                } else {
                    edgeDist = min(distX, distY)
                }

                if edgeDist >= border {
                    continue
                }

                let t = max(0.0, edgeDist / border)
                let falloff = pow(1.0 - t, 2.35)
                let outerRimDist = min(distX, distY)
                let rimBoost = outerRimDist < 1.5 ? (1.0 - outerRimDist / 1.5) * 0.18 : 0.0
                let alpha = min(1.0, falloff * 0.72 + rimBoost)

                let dx = Double(x) - half
                let dy = half - Double(y) // Flip Y so 0..1 goes counter-clockwise visually
                var angleNorm = atan2(dy, dx) / (2.0 * .pi)
                if angleNorm < 0 { angleNorm += 1.0 }
                angleNorm = (angleNorm + phaseOffset).truncatingRemainder(dividingBy: 1.0)

                let scaled = angleNorm * Double(palette.count)
                let idx0 = Int(scaled) % palette.count
                let idx1 = (idx0 + 1) % palette.count
                let frac = scaled - floor(scaled)

                let c0 = palette[idx0]
                let c1 = palette[idx1]
                let r = c0.r + (c1.r - c0.r) * frac
                let g = c0.g + (c1.g - c0.g) * frac
                let b = c0.b + (c1.b - c0.b) * frac

                // Premultiplied RGBA
                let offset = (y * size + x) * 4
                pixels[offset] = UInt8((r * alpha * 255.0).rounded())
                pixels[offset + 1] = UInt8((g * alpha * 255.0).rounded())
                pixels[offset + 2] = UInt8((b * alpha * 255.0).rounded())
                pixels[offset + 3] = UInt8((alpha * 255.0).rounded())
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
