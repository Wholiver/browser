import SwiftUI

/// Pure, uncluttered opening cover page shown before the first configuration step.
/// Features only Lino's mark, a poetic tagline, and a centered Get Started CTA directly on the native frosted shell.
struct CoverStepView: View {
    let onStart: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var appeared = false

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 24) {
                Image("lino-logo-plain")
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 72, height: 72)
                    .foregroundStyle(colors.textPrimary.opacity(colors.isDark ? 0.92 : 0.78))

                VStack(spacing: 10) {
                    Text("Where every click feels light")
                        .font(.system(size: 32, weight: .semibold))
                        .tracking(-0.7)
                        .foregroundStyle(colors.textPrimary)

                    Text("Native speed, quiet Spaces, and focused browsing for macOS")
                        .font(.system(size: 14.5, weight: .regular))
                        .foregroundStyle(colors.textSecondary)
                }
                .multilineTextAlignment(.center)

                OnboardingPrimaryCTA(
                    label: "Get Started",
                    showReturnKey: true,
                    isLarge: true,
                    haptic: .alignment,
                    action: onStart
                )
                .keyboardShortcut(.defaultAction)
                .padding(.top, 8)
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 10)
            .padding(.bottom, 42)

            Spacer()
        }
        .padding(.horizontal, 48)
        .onAppear {
            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.36)) {
                appeared = true
            }
        }
    }
}
