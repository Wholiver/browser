import AppKit
import SwiftUI

struct URLBarButton: View {
    let systemName: String
    let isEnabled: Bool
    let foregroundColor: Color
    let action: () -> Void
    @State private var isHovering = false
    @State private var isPressed = false

    private var cornerRadius: CGFloat {
        10
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(isEnabled ?
                    (isHovering || isPressed ? foregroundColor : foregroundColor.opacity(0.7)) :
                    foregroundColor.opacity(0.25)
                )
                .frame(width: 30, height: 30)
                .background(
                    ConditionallyConcentricRectangle(cornerRadius: cornerRadius)
                        .fill(
                            isEnabled
                                ? (isPressed ? foregroundColor.opacity(0.18) : (isHovering ? foregroundColor.opacity(0.1) : Color.clear))
                                : Color.clear
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .contentShape(Rectangle())
        .overlay(
            NonDraggableButtonOverlay(
                isEnabled: isEnabled,
                onPressChanged: { pressed in isPressed = pressed },
                onAction: action
            )
        )
        .disabled(!isEnabled)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

/// AppKit hit-target overlay that opts out of macOS hidden-titlebar window dragging
/// (`mouseDownCanMoveWindow = false`) and accepts first-mouse clicks even when focus
/// is inside Chromium's `RenderWidgetHostViewCocoa` or an inactive window.
private struct NonDraggableButtonOverlay: NSViewRepresentable {
    let isEnabled: Bool
    let onPressChanged: (Bool) -> Void
    let onAction: () -> Void

    func makeNSView(context: Context) -> ClickNSView {
        let view = ClickNSView(frame: .zero)
        view.isEnabled = isEnabled
        view.onPressChanged = onPressChanged
        view.onAction = onAction
        return view
    }

    func updateNSView(_ nsView: ClickNSView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.onPressChanged = onPressChanged
        nsView.onAction = onAction
    }

    final class ClickNSView: NSView {
        var isEnabled: Bool = true
        var onPressChanged: ((Bool) -> Void)?
        var onAction: (() -> Void)?
        private var trackingPress = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isEnabled }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard isEnabled else { return nil }
            let local = convert(point, from: superview)
            return bounds.contains(local) ? self : nil
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else {
                super.mouseDown(with: event)
                return
            }
            trackingPress = true
            onPressChanged?(true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard trackingPress else { return }
            let local = convert(event.locationInWindow, from: nil)
            onPressChanged?(bounds.contains(local))
        }

        override func mouseUp(with event: NSEvent) {
            guard trackingPress else { return }
            trackingPress = false
            onPressChanged?(false)
            let local = convert(event.locationInWindow, from: nil)
            if isEnabled, bounds.contains(local) {
                onAction?()
            }
        }
    }
}
