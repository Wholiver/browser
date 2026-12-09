import AppKit
import SwiftUI

struct FloatingSidebarOverlay: View {
    @EnvironmentObject private var sidebarManager: SidebarManager

    @Binding var showFloatingSidebar: Bool
    @Binding var isMouseOverSidebar: Bool

    let isDownloadsOpen: Bool

    @State private var dragWidth: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let totalWidth = geo.size.width
            let maxWidth = max(SidebarManager.minSidebarWidth, min(SidebarManager.maxSidebarWidth, totalWidth * 0.35))
            let baseWidth = sidebarManager.clampedSidebarWidth(for: totalWidth)
            let floatingWidth = min(max(SidebarManager.minSidebarWidth, dragWidth ?? baseWidth), maxWidth)

            let isPrimary = sidebarManager.sidebarPosition == .primary

            ZStack(alignment: isPrimary ? .leading : .trailing) {
                if showFloatingSidebar || dragWidth != nil {
                    FloatingSidebar()
                        .frame(width: floatingWidth)
                        .overlay(alignment: isPrimary ? .trailing : .leading) {
                            ResizeHandle(
                                dragWidth: $dragWidth,
                                sidebarManager: sidebarManager,
                                minWidth: SidebarManager.minSidebarWidth,
                                maxWidth: maxWidth
                            )
                        }
                        .transition(.move(edge: isPrimary ? .leading : .trailing).combined(with: .opacity))
                        .zIndex(3)
                }

                HStack(spacing: 0) {
                    if isPrimary {
                        hoverStrip(width: showFloatingSidebar ? floatingWidth : 10)
                        // Near-full-window spacer must not steal Finder → page drops.
                        Spacer().allowsHitTesting(false)
                    } else {
                        Spacer().allowsHitTesting(false)
                        hoverStrip(width: showFloatingSidebar ? floatingWidth : 10)
                    }
                }
                .zIndex(2)
            }
            .animation(
                dragWidth == nil ? .spring(response: 0.24, dampingFraction: 0.88) : nil,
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
    @Binding var dragWidth: CGFloat?
    let sidebarManager: SidebarManager
    let minWidth: CGFloat
    let maxWidth: CGFloat
    @State private var dragStartWidth: CGFloat?
    @State private var isHovering = false

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 14)
            .contentShape(Rectangle())
            .onHover { hovering in
                guard hovering != isHovering else { return }
                isHovering = hovering
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .onDisappear {
                if isHovering {
                    isHovering = false
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        let startWidth = dragStartWidth ?? CGFloat(sidebarManager.sidebarWidth)
                        if dragStartWidth == nil {
                            dragStartWidth = startWidth
                        }
                        let proposedWidth: CGFloat = if sidebarManager.sidebarPosition == .primary {
                            startWidth + value.translation.width
                        } else {
                            startWidth - value.translation.width
                        }
                        dragWidth = min(max(proposedWidth, minWidth), maxWidth)
                    }
                    .onEnded { _ in
                        if let width = dragWidth {
                            sidebarManager.sidebarWidth = Double(width)
                        }
                        dragStartWidth = nil
                        dragWidth = nil
                    }
            )
    }
}
