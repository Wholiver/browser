import AppKit
import SwiftUI

struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let win = view?.window, self.window !== win {
                self.window = win
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let win = nsView.window, self.window !== win {
            DispatchQueue.main.async {
                if self.window !== win {
                    self.window = win
                }
            }
        }
    }
}
