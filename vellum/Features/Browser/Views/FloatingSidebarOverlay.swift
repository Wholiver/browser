import SwiftUI

struct FloatingSidebarOverlay: View {
    static let minFraction: CGFloat = 0.16
    static let maxFraction: CGFloat = 0.30

    @EnvironmentObject private var sidebarManager: SidebarManager

    @Binding var showFloatingSidebar: Bool
    @Binding var isMouseOverSidebar: Bool

    var sidebarFraction: FractionHolder
    let isDownloadsOpen: Bool

    @State private var dragFraction: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let totalWidth = geo.size.width
            let minFraction = Self.minFraction
            let maxFraction = Self.maxFraction
            let currentFraction = dragFraction ?? sidebarFraction.value
            let clampedFraction = min(max(currentFraction, minFraction), maxFraction)
            let floatingWidth = max(0, min(totalWidth * clampedFraction, totalWidth))

            let isPrimary = sidebarManager.sidebarPosition == .primary
            let hiddenOffset = isPrimary ? -(floatingWidth + 16) : (floatingWidth + 16)

            ZStack(alignment: isPrimary ? .leading : .trailing) {
                if showFloatingSidebar || dragFraction != nil {
                    FloatingSidebar()
                        .frame(width: floatingWidth)
                        .overlay(alignment: isPrimary ? .trailing : .leading) {
                            ResizeHandle(
                                dragFraction: $dragFraction,
                                sidebarFraction: sidebarFraction,
                                sidebarPosition: sidebarManager.sidebarPosition,
                                totalWidth: totalWidth,
                                minFraction: minFraction,
                                maxFraction: maxFraction
                            )
                        }
                        .transition(.move(edge: isPrimary ? .leading : .trailing).combined(with: .opacity))
                        .zIndex(3)
                }

                HStack(spacing: 0) {
                    if isPrimary {
                        hoverStrip(width: showFloatingSidebar ? floatingWidth : 10)
                        Spacer()
                    } else {
                        Spacer()
                        hoverStrip(width: showFloatingSidebar ? floatingWidth : 10)
                    }
                }
                .zIndex(2)
            }
            .animation(
                dragFraction == nil ? .spring(response: 0.24, dampingFraction: 0.88) : nil,
                value: showFloatingSidebar
            )
        }
    }

    private func hoverStrip(width: CGFloat) -> some View {
        Color.clear
            .frame(width: width)
            .overlay(
                GlobalMouseTrackingArea(
                    mouseEntered: Binding(
                        get: { showFloatingSidebar },
                        set: { newValue in
                            isMouseOverSidebar = newValue
                            if !newValue, isDownloadsOpen {
                                return
                            }
                            showFloatingSidebar = newValue
                        }
                    ),
                    edge: sidebarManager.sidebarPosition == .primary ? .left : .right,
                    padding: 40,
                    slack: 8
                )
            )
    }
}

private struct ResizeHandle: View {
    @Binding var dragFraction: CGFloat?
    var sidebarFraction: FractionHolder
    let sidebarPosition: SidebarPosition
    let totalWidth: CGFloat
    let minFraction: CGFloat
    let maxFraction: CGFloat
    @State private var dragStartWidth: CGFloat?

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 14)
        #if targetEnvironment(macCatalyst) || os(macOS)
            .cursor(NSCursor.resizeLeftRight)
        #endif
            .contentShape(Rectangle())
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        let startWidth = dragStartWidth ?? (totalWidth * sidebarFraction.value)
                        if dragStartWidth == nil {
                            dragStartWidth = startWidth
                        }
                        let proposedWidth: CGFloat = if sidebarPosition == .primary {
                            max(0, min(startWidth + value.translation.width, totalWidth))
                        } else {
                            max(0, min(startWidth - value.translation.width, totalWidth))
                        }

                        let newFraction = proposedWidth / max(totalWidth, 1)
                        dragFraction = min(max(newFraction, minFraction), maxFraction)
                    }
                    .onEnded { _ in
                        if let fraction = dragFraction {
                            sidebarFraction.value = fraction
                        }
                        dragStartWidth = nil
                        dragFraction = nil
                    }
            )
    }
}
