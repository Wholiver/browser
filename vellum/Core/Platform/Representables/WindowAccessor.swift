import AppKit
import SwiftUI

struct WindowAccessor: NSViewRepresentable {
    @Binding var isFullscreen: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator {
        var parent: WindowAccessor
        var observers: [NSObjectProtocol] = []
        weak var observedWindow: NSWindow?
        var lastAppliedFullscreen: Bool?

        init(_ parent: WindowAccessor) {
            self.parent = parent
        }

        deinit {
            removeObservers()
        }

        func removeObservers() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }

        func attachIfNeeded(to window: NSWindow) {
            if observedWindow === window {
                updateTrafficLightsIfNeeded(for: window, isFullscreen: parent.isFullscreen)
                return
            }

            removeObservers()
            observedWindow = window

            let initialFullscreen = window.styleMask.contains(.fullScreen)
            if parent.isFullscreen != initialFullscreen {
                parent.isFullscreen = initialFullscreen
            }

            let enterObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willEnterFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] notification in
                guard let self, let win = notification.object as? NSWindow else { return }
                if !self.parent.isFullscreen {
                    self.parent.isFullscreen = true
                }
                self.updateTrafficLightsIfNeeded(for: win, isFullscreen: true)
            }

            let exitObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] notification in
                guard let self, let win = notification.object as? NSWindow else { return }
                if self.parent.isFullscreen {
                    self.parent.isFullscreen = false
                }
                self.updateTrafficLightsIfNeeded(for: win, isFullscreen: false)
            }

            observers = [enterObserver, exitObserver]
            lastAppliedFullscreen = nil
            updateTrafficLightsIfNeeded(for: window, isFullscreen: initialFullscreen)
        }

        func updateTrafficLightsIfNeeded(for window: NSWindow, isFullscreen: Bool) {
            guard lastAppliedFullscreen != isFullscreen else { return }
            lastAppliedFullscreen = isFullscreen
            let shouldHide = !isFullscreen
            for type in [
                NSWindow.ButtonType.closeButton,
                .miniaturizeButton,
                .zoomButton
            ] {
                guard let button = window.standardWindowButton(type) else { continue }
                if button.isHidden != shouldHide {
                    button.animator().isHidden = shouldHide
                }
            }
        }
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator

        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            coordinator.attachIfNeeded(to: window)
        }

        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parent = self
        guard let window = nsView.window else { return }
        context.coordinator.attachIfNeeded(to: window)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeObservers()
        coordinator.observedWindow = nil
    }
}
