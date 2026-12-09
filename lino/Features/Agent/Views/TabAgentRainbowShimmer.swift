import AppKit
import QuartzCore
import SwiftUI

/// Isolated seamless rainbow shimmer overlay for tabs currently operated by an Agent.
/// Uses a periodic 3-cycle `CAGradientLayer` animated via CoreAnimation `position.x`
/// so SwiftUI re-renders (hover, cursor updates, selection) never interrupt or flash it.
struct TabAgentRainbowShimmer: View {
    let tabID: UUID
    let isSelected: Bool
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var agentTracker = AgentActivityTracker.shared
    @ObservedObject private var settings = SettingsStore.shared

    private var isActive: Bool {
        settings.agentInterfaceEnabled && agentTracker.isTabActive(tabID)
    }

    private var surfaceOpacity: Float {
        if isSelected {
            return colorScheme == .dark ? 0.20 : 0.18
        }
        return colorScheme == .dark ? 0.16 : 0.12
    }

    private var borderOpacity: Float {
        if isSelected {
            return colorScheme == .dark ? 0.80 : 0.72
        }
        return colorScheme == .dark ? 0.68 : 0.58
    }

    var body: some View {
        ZStack {
            if isActive {
                TabAgentRainbowShimmerRepresentable(
                    cornerRadius: cornerRadius,
                    surfaceOpacity: surfaceOpacity,
                    borderOpacity: borderOpacity
                )
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.25), value: isActive)
    }
}

private struct TabAgentRainbowShimmerRepresentable: NSViewRepresentable {
    let cornerRadius: CGFloat
    let surfaceOpacity: Float
    let borderOpacity: Float

    func makeNSView(context: Context) -> TabAgentRainbowShimmerNSView {
        let view = TabAgentRainbowShimmerNSView()
        view.configure(
            cornerRadius: cornerRadius,
            surfaceOpacity: surfaceOpacity,
            borderOpacity: borderOpacity
        )
        return view
    }

    func updateNSView(_ nsView: TabAgentRainbowShimmerNSView, context: Context) {
        nsView.configure(
            cornerRadius: cornerRadius,
            surfaceOpacity: surfaceOpacity,
            borderOpacity: borderOpacity
        )
    }
}

final class TabAgentRainbowShimmerNSView: NSView {
    private let surfaceGradient = CAGradientLayer()
    private let borderContainer = CALayer()
    private let borderGradient = CAGradientLayer()
    private let borderMask = CAShapeLayer()

    private var appliedSize: CGSize = .zero
    private var appliedCornerRadius: CGFloat = -1
    private var appliedSurfaceOpacity: Float = -1
    private var appliedBorderOpacity: Float = -1
    private var reduceMotionObserver: NSObjectProtocol?

    private static let cycleDuration: CFTimeInterval = 4.2
    private static let diagonalShear: CGFloat = -0.26

    private static let baseColors: [CGColor] = [
        NSColor(srgbRed: 0.98, green: 0.48, blue: 0.30, alpha: 1).cgColor, // Warm Coral
        NSColor(srgbRed: 0.95, green: 0.32, blue: 0.52, alpha: 1).cgColor, // Rose
        NSColor(srgbRed: 0.82, green: 0.34, blue: 0.92, alpha: 1).cgColor, // Soft Magenta
        NSColor(srgbRed: 0.50, green: 0.38, blue: 0.98, alpha: 1).cgColor, // Violet
        NSColor(srgbRed: 0.28, green: 0.58, blue: 0.98, alpha: 1).cgColor, // Luminous Blue
        NSColor(srgbRed: 0.97, green: 0.68, blue: 0.24, alpha: 1).cgColor  // Warm Amber
    ]

    private static let tiledColors: [CGColor] = {
        let count = baseColors.count
        return (0...(count * 3)).map { baseColors[$0 % count] }
    }()

    private static let tiledLocations: [NSNumber] = {
        let total = Double(baseColors.count * 3)
        return (0...(baseColors.count * 3)).map { NSNumber(value: Double($0) / total) }
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setupLayers()
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncAnimations(forceRestart: true)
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

    override var isHidden: Bool {
        didSet {
            if oldValue != isHidden {
                syncAnimations(forceRestart: false)
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncAnimations(forceRestart: false)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        guard appliedSize != bounds.size else { return }
        appliedSize = bounds.size
        updateLayerGeometry()
        syncAnimations(forceRestart: true)
    }

    func configure(cornerRadius: CGFloat, surfaceOpacity: Float, borderOpacity: Float) {
        guard let rootLayer = layer else { return }
        if appliedCornerRadius != cornerRadius {
            appliedCornerRadius = cornerRadius
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rootLayer.cornerRadius = cornerRadius
            rootLayer.cornerCurve = .continuous
            rootLayer.masksToBounds = cornerRadius > 0
            CATransaction.commit()
            if bounds.width > 0, bounds.height > 0 {
                updateBorderMaskPath()
            }
        }
        if appliedSurfaceOpacity != surfaceOpacity {
            appliedSurfaceOpacity = surfaceOpacity
            surfaceGradient.opacity = surfaceOpacity
        }
        if appliedBorderOpacity != borderOpacity {
            appliedBorderOpacity = borderOpacity
            borderContainer.opacity = borderOpacity
        }
    }

    private func setupLayers() {
        let rootLayer = layer ?? {
            let created = CALayer()
            layer = created
            return created
        }()

        configureGradientLayer(surfaceGradient)
        configureGradientLayer(borderGradient)

        borderMask.fillColor = nil
        borderMask.strokeColor = NSColor.white.cgColor
        borderMask.lineWidth = 1.25
        borderMask.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]

        borderContainer.mask = borderMask
        borderContainer.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        borderContainer.addSublayer(borderGradient)

        rootLayer.addSublayer(surfaceGradient)
        rootLayer.addSublayer(borderContainer)
    }

    private func configureGradientLayer(_ gradient: CAGradientLayer) {
        gradient.type = .axial
        gradient.colors = Self.tiledColors
        gradient.locations = Self.tiledLocations
        gradient.startPoint = CGPoint(x: 0.0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1.0, y: 0.5)
        gradient.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "transform": NSNull()
        ]
    }

    private func resolvedCycleWidth() -> CGFloat {
        max(240, bounds.width * 1.25)
    }

    private func updateLayerGeometry() {
        let cycleWidth = resolvedCycleWidth()
        let extraHeight = bounds.height * 0.5
        let gradientBounds = CGRect(
            x: 0,
            y: 0,
            width: cycleWidth * 3.0,
            height: bounds.height + extraHeight
        )
        let basePosition = CGPoint(x: bounds.midX, y: bounds.midY)
        let shear = CATransform3DMakeAffineTransform(
            CGAffineTransform(a: 1, b: 0, c: Self.diagonalShear, d: 1, tx: 0, ty: 0)
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderContainer.frame = bounds

        for gradient in [surfaceGradient, borderGradient] {
            gradient.transform = CATransform3DIdentity
            gradient.bounds = gradientBounds
            gradient.position = basePosition
            gradient.transform = shear
        }
        CATransaction.commit()

        updateBorderMaskPath()
    }

    private func updateBorderMaskPath() {
        let inset: CGFloat = 0.625
        let insetRect = bounds.insetBy(dx: inset, dy: inset)
        guard insetRect.width > 0, insetRect.height > 0 else { return }
        let effectiveRadius = max(0, appliedCornerRadius - inset)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        borderMask.frame = bounds
        borderMask.path = CGPath(
            roundedRect: insetRect,
            cornerWidth: effectiveRadius,
            cornerHeight: effectiveRadius,
            transform: nil
        )
        CATransaction.commit()
    }

    private func syncAnimations(forceRestart: Bool) {
        let key = "tabAgentRainbowFlow"
        guard window != nil, !isHidden, bounds.width > 0 else {
            surfaceGradient.removeAnimation(forKey: key)
            borderGradient.removeAnimation(forKey: key)
            return
        }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            surfaceGradient.removeAnimation(forKey: key)
            borderGradient.removeAnimation(forKey: key)
            return
        }

        if !forceRestart, surfaceGradient.animation(forKey: key) != nil {
            return
        }

        let cycleWidth = resolvedCycleWidth()
        let baseX = bounds.midX
        let flow = CABasicAnimation(keyPath: "position.x")
        flow.fromValue = baseX - cycleWidth * 0.5
        flow.toValue = baseX + cycleWidth * 0.5
        flow.duration = Self.cycleDuration
        flow.repeatCount = .infinity
        flow.isRemovedOnCompletion = false
        flow.timingFunction = CAMediaTimingFunction(name: .linear)

        surfaceGradient.add(flow, forKey: key)
        borderGradient.add(flow, forKey: key)
    }
}
