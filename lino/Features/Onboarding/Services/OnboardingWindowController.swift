import AppKit
import SwiftData
import SwiftUI

enum OnboardingLaunchMode {
    case firstLaunch
    case revisit
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let shared = OnboardingWindowController()

    private var window: NSWindow?
    private var launchMode: OnboardingLaunchMode = .firstLaunch
    private var didFinishCallback = false
    private var completionHandler: ((UUID?) -> Void)?

    var isVisible: Bool {
        window?.isVisible == true
    }

    var isFirstLaunchActive: Bool {
        isVisible && launchMode == .firstLaunch
    }

    func show(mode: OnboardingLaunchMode, onFinish: ((UUID?) -> Void)? = nil) {
        if let existing = window, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        launchMode = mode
        didFinishCallback = false
        completionHandler = onFinish

        let viewModel = OnboardingViewModel { [weak self] preferredContainerID in
            self?.finishAndClose(preferredContainerID: preferredContainerID)
        }

        let rootView = LocalizedEnvironmentWrapper {
            OnboardingRootView(viewModel: viewModel)
        }
        .environmentObject(AppearanceManager.shared)
        .environmentObject(DefaultBrowserManager.shared)
        .environmentObject(ToastManager.shared)
        .withTheme()

        let size = NSSize(width: 920, height: 620)
        let containerView = NSView(frame: NSRect(origin: .zero, size: size))
        containerView.wantsLayer = true

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.safeAreaRegions = []
        hostingView.sizingOptions = []
        hostingView.frame = containerView.bounds
        hostingView.autoresizingMask = [.width, .height]
        containerView.addSubview(hostingView)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.string("Welcome")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.contentView = containerView
        window.contentMinSize = size
        window.contentMaxSize = size
        window.setContentSize(size)
        window.center()
        window.delegate = self

        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func bringToFront() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func finishAndClose(preferredContainerID: UUID?) {
        guard !didFinishCallback else { return }
        didFinishCallback = true

        let callback = completionHandler
        completionHandler = nil
        let targetWindow = window
        window = nil
        targetWindow?.delegate = nil
        targetWindow?.close()

        callback?(preferredContainerID)
    }

    func windowWillClose(_ notification: Notification) {
        guard !didFinishCallback else { return }
        didFinishCallback = true

        if launchMode == .firstLaunch {
            OnboardingManager.shared.markCompleted()
        }

        let callback = completionHandler
        completionHandler = nil
        window = nil
        callback?(nil)
    }
}
