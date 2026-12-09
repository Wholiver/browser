import SwiftUI

struct FloatingURLBar: View {
    @Binding var showFloatingURLBar: Bool
    @Binding var isMouseOverURLBar: Bool

    private var triggerAreaPadding: CGFloat {
        showFloatingURLBar ? 50 : 16
    }

    var body: some View {
        ZStack(alignment: .top) {
            if showFloatingURLBar {
                URLBar(
                    onSidebarToggle: {
                        NotificationCenter.default.post(
                            name: .toggleSidebar, object: nil
                        )
                    }
                )
                .shadow(color: Color.black.opacity(0.2), radius: 10, y: 4)
                .overlay(
                    Rectangle()
                        .frame(height: 0.5)
                        .foregroundColor(Color(.separatorColor)),
                    alignment: .bottom
                )
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(1)
            }

            VStack(alignment: .leading, spacing: 0) {
                hoverStrip(width: .infinity)
                Spacer(minLength: 0).allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity)
            .frame(height: triggerAreaPadding)
            // Only the hover strip should participate in hit testing / drag destination lookup.
            .allowsHitTesting(true)
        }
    }

    private func hoverStrip(width: CGFloat) -> some View {
        Color.clear
            .overlay(
                GlobalMouseTrackingArea(
                    mouseEntered: Binding(
                        get: { showFloatingURLBar },
                        set: { newValue in
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                isMouseOverURLBar = newValue
                                showFloatingURLBar = newValue
                            }
                        }
                    ),
                    edge: .top,
                    padding: triggerAreaPadding,
                    slack: 8
                )
            )
    }
}
