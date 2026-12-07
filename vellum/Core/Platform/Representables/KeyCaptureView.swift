import SwiftUI

struct KeyCaptureView: NSViewRepresentable {
    private let onKeyDown: (NSEvent) -> NSEvent?

    init(onKeyDown: @escaping (NSEvent) -> Void) {
        self.onKeyDown = { event in
            onKeyDown(event)
            return event
        }
    }

    init(onKeyDownResult: @escaping (NSEvent) -> NSEvent?) {
        self.onKeyDown = onKeyDownResult
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.update(hostView: view, onKeyDown: onKeyDown)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.update(hostView: nsView, onKeyDown: onKeyDown)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
}

extension KeyCaptureView {
    final class Coordinator {
        private var monitor: Any?
        private weak var hostView: NSView?
        private var onKeyDown: ((NSEvent) -> NSEvent?)?

        func update(hostView: NSView, onKeyDown: @escaping (NSEvent) -> NSEvent?) {
            self.hostView = hostView
            self.onKeyDown = onKeyDown

            guard monitor == nil else { return }

            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                guard let self else { return event }
                if let hostWindow = self.hostView?.window, event.window !== hostWindow {
                    return event
                }
                return self.onKeyDown?(event) ?? event
            }
        }

        func removeMonitor() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
