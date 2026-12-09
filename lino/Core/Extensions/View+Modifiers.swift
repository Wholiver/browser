#if DEBUG && canImport(Inject)
import Inject
#endif
import SwiftUI

extension View {
    func gradientAnimatingBorder(color: Color, trigger: Bool) -> some View {
        modifier(
            GradientAnimatingBorder(
                color: color,
                trigger: trigger
            )
        )
    }

    func withTheme() -> some View {
        self.modifier(ThemeProvider())
    }

    @ViewBuilder
    func enableInjectionIfDebug() -> some View {
        #if DEBUG && canImport(Inject)
            self.enableInjection()
        #else
            self
        #endif
    }
}
