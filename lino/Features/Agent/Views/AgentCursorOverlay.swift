import SwiftUI

/// Isolated overlay that renders the Agent's pointer and live status tag
/// over the active tab without invalidating `BrowserWebContentView` or `BrowserPageView`.
struct AgentCursorOverlay: View {
    let tabID: UUID

    @ObservedObject private var agentTracker = AgentActivityTracker.shared
    @ObservedObject private var settings = SettingsStore.shared

    private var shouldShow: Bool {
        settings.agentInterfaceEnabled && agentTracker.isTabActive(tabID)
    }

    var body: some View {
        ZStack {
            if shouldShow {
                let state = agentTracker.cursorState(for: tabID) ?? AgentCursorState(
                    point: nil,
                    status: "Active",
                    isBusy: false,
                    lastUpdatedAt: .distantPast
                )
                AgentCursorCanvas(state: state)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: shouldShow)
    }
}

/// Pure, testable geometry solver that keeps the cursor tip locked onto its exact
/// target coordinate while keeping the trailing status tag inside the viewport.
struct AgentCursorLayout: Equatable {
    let tipPoint: CGPoint
    let flipsTagHorizontally: Bool
    let flipsTagVertically: Bool

    static let edgePadding: CGFloat = 6
    static let horizontalFlipThreshold: CGFloat = 148
    static let verticalFlipThreshold: CGFloat = 46

    static func resolve(target: CGPoint?, in size: CGSize) -> AgentCursorLayout {
        let rawPoint = target ?? CGPoint(
            x: max(80, size.width * 0.52),
            y: max(60, size.height * 0.38)
        )

        let maxX = max(edgePadding, size.width - edgePadding)
        let maxY = max(edgePadding, size.height - edgePadding)
        let clampedX = min(max(rawPoint.x, edgePadding), maxX)
        let clampedY = min(max(rawPoint.y, edgePadding), maxY)

        let flipX = size.width > 200 && clampedX > size.width - horizontalFlipThreshold
        let flipY = size.height > 100 && clampedY > size.height - verticalFlipThreshold

        return AgentCursorLayout(
            tipPoint: CGPoint(x: clampedX, y: clampedY),
            flipsTagHorizontally: flipX,
            flipsTagVertically: flipY
        )
    }

    static func displayLabel(status: String, isBusy: Bool, reduceMotion: Bool) -> String {
        let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isBusy && (trimmed.isEmpty || trimmed == "Active") {
            return "Agent"
        }
        guard isBusy && !reduceMotion else {
            return trimmed.isEmpty ? "Agent" : trimmed
        }
        if trimmed.hasSuffix("…") {
            return String(trimmed.dropLast())
        }
        if trimmed.hasSuffix("...") {
            return String(trimmed.dropLast(3))
        }
        return trimmed
    }
}

struct AgentCursorCanvas: View {
    let state: AgentCursorState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clickPulseID: UUID?
    @State private var isPressingPointer = false

    private var pointerAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .spring(response: 0.26, dampingFraction: 0.96)
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = AgentCursorLayout.resolve(target: state.point, in: proxy.size)
            let label = AgentCursorLayout.displayLabel(
                status: state.status,
                isBusy: state.isBusy,
                reduceMotion: reduceMotion
            )

            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: 0, height: 0)
                    .overlay(alignment: .center) {
                        if let clickPulseID, !reduceMotion {
                            AgentCursorClickRipple()
                                .id(clickPulseID)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        AgentCursorIconView()
                            .fixedSize()
                            .scaleEffect(isPressingPointer ? 0.92 : 1.0, anchor: .topLeading)
                            .offset(
                                x: -AgentCursorIconView.tipOffset.x,
                                y: -AgentCursorIconView.tipOffset.y
                            )
                    }
                    .overlay(alignment: layout.flipsTagHorizontally ? .topTrailing : .topLeading) {
                        AgentCursorStatusTag(
                            label: label,
                            isBusy: state.isBusy,
                            flipsHorizontally: layout.flipsTagHorizontally,
                            reduceMotion: reduceMotion
                        )
                        .fixedSize()
                        .offset(
                            x: layout.flipsTagHorizontally ? -3 : 12.5,
                            y: layout.flipsTagVertically ? -26 : 13
                        )
                    }
                    .offset(x: layout.tipPoint.x, y: layout.tipPoint.y)
                    .animation(pointerAnimation, value: layout.tipPoint)
                    .animation(.easeOut(duration: 0.16), value: layout.flipsTagHorizontally)
                    .animation(.easeOut(duration: 0.16), value: layout.flipsTagVertically)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .onChange(of: state.lastUpdatedAt) { _, _ in
            triggerClickFeedbackIfNeeded()
        }
    }

    private func triggerClickFeedbackIfNeeded() {
        guard !reduceMotion, state.isBusy else { return }
        guard state.status.lowercased().hasPrefix("click") else { return }

        clickPulseID = UUID()
        withAnimation(.easeOut(duration: 0.09)) {
            isPressingPointer = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            withAnimation(.easeOut(duration: 0.16)) {
                isPressingPointer = false
            }
        }
    }
}

/// Precision top-left drafting pointer styled in Lino's restrained slate palette
/// with a crisp white rim so it stays legible over both bright and dark web pages.
struct AgentCursorIconView: View {
    static let canvasSize = CGSize(width: 20, height: 22)
    static let tipOffset = CGPoint(x: 2.5, y: 2.2)

    private static let slateTop = Color(red: 0.32, green: 0.47, blue: 0.69)    // #5278B0
    private static let slateBottom = Color(red: 0.24, green: 0.38, blue: 0.59) // #3E6196

    var body: some View {
        ZStack {
            AgentCursorPointerShape()
                .stroke(
                    Color.white,
                    style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round)
                )

            AgentCursorPointerShape()
                .fill(
                    LinearGradient(
                        colors: [Self.slateTop, Self.slateBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            AgentCursorPointerShape()
                .stroke(
                    Color.white.opacity(0.24),
                    style: StrokeStyle(lineWidth: 0.5, lineCap: .round, lineJoin: .round)
                )
        }
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
        .shadow(color: .black.opacity(0.16), radius: 0.75, x: 0, y: 0.5)
        .shadow(color: .black.opacity(0.20), radius: 3.0, x: 0, y: 1.5)
    }
}

struct AgentCursorPointerShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scaleX = rect.width / 20.0
        let scaleY = rect.height / 22.0
        let cornerScale = min(scaleX, scaleY)

        func point(_ posX: CGFloat, _ posY: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + posX * scaleX, y: rect.minY + posY * scaleY)
        }

        // Exact tip sits at (2.5, 2.2); sleek ~38° pointer wedge with a recessed notch
        // along the angle bisector for balanced optical poise.
        let tip = point(2.5, 2.2)
        let leftWing = point(5.3, 18.4)
        let notch = point(8.6, 12.1)
        let rightWing = point(15.0, 10.6)

        var path = Path()
        let start = CGPoint(x: (tip.x + leftWing.x) * 0.5, y: (tip.y + leftWing.y) * 0.5)
        path.move(to: start)
        path.addArc(tangent1End: leftWing, tangent2End: notch, radius: 1.0 * cornerScale)
        path.addArc(tangent1End: notch, tangent2End: rightWing, radius: 1.35 * cornerScale)
        path.addArc(tangent1End: rightWing, tangent2End: tip, radius: 1.0 * cornerScale)
        path.addArc(tangent1End: tip, tangent2End: leftWing, radius: 0.55 * cornerScale)
        path.closeSubpath()
        return path
    }
}

private struct AgentCursorStatusTag: View {
    let label: String
    let isBusy: Bool
    let flipsHorizontally: Bool
    let reduceMotion: Bool

    private static let inkSurface = Color(red: 0.090, green: 0.094, blue: 0.110)   // #17181C
    private static let paperText = Color(red: 0.961, green: 0.949, blue: 0.929)    // #F5F2ED
    private static let slateDot = Color(red: 0.435, green: 0.588, blue: 0.800)     // #6F96CC

    private var tagShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: flipsHorizontally ? 7 : 2.5,
            bottomLeadingRadius: 7,
            bottomTrailingRadius: 7,
            topTrailingRadius: flipsHorizontally ? 2.5 : 7,
            style: .continuous
        )
    }

    var body: some View {
        HStack(spacing: 5.5) {
            AgentCursorActivityGlyph(isBusy: isBusy, reduceMotion: reduceMotion, tint: Self.slateDot)
                .frame(width: 8.5, height: 8.5)

            Text(label)
                .font(.system(size: 11, weight: .medium))
                .tracking(0.05)
                .monospacedDigit()
                .foregroundStyle(Self.paperText.opacity(isBusy ? 0.98 : 0.92))
                .lineLimit(1)
                .contentTransition(.opacity)
        }
        .padding(.leading, 6.5)
        .padding(.trailing, 8.5)
        .padding(.vertical, 3.5)
        .background(
            tagShape
                .fill(Self.inkSurface.opacity(0.95))
        )
        .overlay(
            tagShape
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.22), radius: 1.0, x: 0, y: 0.5)
        .shadow(color: .black.opacity(0.18), radius: 5.0, x: 0, y: 2.0)
        .opacity(isBusy ? 1.0 : 0.94)
        .animation(.easeOut(duration: 0.16), value: label)
        .animation(.easeOut(duration: 0.16), value: isBusy)
    }
}

struct AgentCursorActivityGlyph: View {
    let isBusy: Bool
    let reduceMotion: Bool
    let tint: Color
    var lineWidth: CGFloat = 1.35
    var dotSize: CGFloat = 5

    @State private var rotationDegrees: Double = 0

    var body: some View {
        ZStack {
            if isBusy && !reduceMotion {
                Circle()
                    .trim(from: 0.0, to: 0.72)
                    .stroke(
                        tint,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(rotationDegrees))
                    .onAppear {
                        rotationDegrees = 0
                        withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                            rotationDegrees = 360
                        }
                    }
                    .onDisappear {
                        rotationDegrees = 0
                    }
            } else {
                Circle()
                    .fill(tint.opacity(isBusy ? 1.0 : 0.88))
                    .frame(width: dotSize, height: dotSize)
            }
        }
    }
}

private struct AgentCursorClickRipple: View {
    @State private var expanded = false

    private static let slateRing = Color(red: 0.29, green: 0.435, blue: 0.647) // #4A6FA5

    var body: some View {
        Circle()
            .stroke(Self.slateRing, lineWidth: 1.25)
            .frame(width: 24, height: 24)
            .scaleEffect(expanded ? 1.08 : 0.28)
            .opacity(expanded ? 0.0 : 0.62)
            .onAppear {
                withAnimation(.easeOut(duration: 0.36)) {
                    expanded = true
                }
            }
    }
}

#Preview("Agent Cursor & Hover Guard") {
    VStack(spacing: 0) {
        ZStack {
            Color(red: 0.96, green: 0.96, blue: 0.965)
            HStack(spacing: 0) {
                Text("Learn more")
                    .font(.system(size: 16))
                    .underline()
                    .foregroundStyle(Color(red: 0.0, green: 0.0, blue: 0.93))
            }
            .position(x: 190, y: 82)

            AgentCursorCanvas(
                state: AgentCursorState(
                    point: CGPoint(x: 208, y: 82),
                    status: "Active",
                    isBusy: false,
                    lastUpdatedAt: Date()
                )
            )
        }
        .frame(width: 440, height: 150)

        ZStack {
            Color(red: 0.09, green: 0.095, blue: 0.11)
            Text("Deploy changes")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                )
                .position(x: 210, y: 78)

            AgentCursorCanvas(
                state: AgentCursorState(
                    point: CGPoint(x: 222, y: 78),
                    status: "Clicking…",
                    isBusy: true,
                    lastUpdatedAt: Date()
                )
            )
        }
        .frame(width: 440, height: 150)
    }
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
}
