import SwiftUI

/*
 * KeyModifierListener is an ObservableObject that monitors keyboard modifier key changes and global key down events.
 *
 * It publishes the current modifier flags via the `modifierFlags` property, which updates whenever modifier keys are pressed or released.
 *
 * Additionally, it allows registering custom handlers for key down events using `registerKeyDownHandler`.
 * If any registered handler returns true, the event is consumed and not propagated further.
 *
 *
 * Why not use onKeyPressed?
 *
 * SwiftUI's .onKeyPress modifier is attached to specific views and only triggers when that view has keyboard focus.
 * In contrast, KeyModifierListener uses NSEvent monitors to capture modifier flag changes and key down events
 * globally across the entire application,
 * regardless of focus. This enables app-wide keyboard shortcuts and consistent modifier state tracking.
 *
 * Also, it's not possible to use onKeyPressed to detect modifier key changes like if modifier is released.
 *
 * Usage:
 * let listener = KeyModifierListener()
 * @StateObject var keyListener = listener // In a SwiftUI View
 *
 * listener.registerKeyDownHandler { event in
 *     if event.modifierFlags.contains(.command) && event.keyCode == 12 { // Command + Q
 *         print("Command + Q pressed")
 *         return true // Consume the event
 *     }
 *     return false
 * }
 */

final class KeyModifierListener: ObservableObject {
    private static let relevantMask: NSEvent.ModifierFlags = [.command, .option, .shift, .control]

    @Published var modifierFlags = NSEvent.ModifierFlags([])

    private var flagsMonitor: Any?
    private var keyDownMonitor: Any?

    init() {
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self else { return event }
            let normalized = event.modifierFlags.intersection(Self.relevantMask)
            if self.modifierFlags != normalized {
                self.modifierFlags = normalized
            }
            return event
        }

        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.handleGlobalKeyDown(event) {
                return nil
            }
            return event
        }
    }

    deinit {
        stop()
    }

    func stop() {
        if let flagsMonitor {
            NSEvent.removeMonitor(flagsMonitor)
            self.flagsMonitor = nil
        }
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
            self.keyDownMonitor = nil
        }
        keyDownHandlers.removeAll()
    }

    typealias KeyDownHandler = (NSEvent) -> Bool

    private var keyDownHandlers: [(id: UUID, handler: KeyDownHandler)] = []

    @discardableResult
    func registerKeyDownHandler(_ handler: @escaping KeyDownHandler) -> UUID {
        let id = UUID()
        keyDownHandlers.append((id: id, handler: handler))
        return id
    }

    func removeKeyDownHandler(_ id: UUID) {
        keyDownHandlers.removeAll { $0.id == id }
    }

    private func handleGlobalKeyDown(_ event: NSEvent) -> Bool {
        for entry in keyDownHandlers {
            if entry.handler(event) {
                return true
            }
        }
        return false
    }
}
