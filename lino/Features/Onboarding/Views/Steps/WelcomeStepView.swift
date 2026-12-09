import SwiftUI

/// Step 1 (Language selection) sitting cleanly above the persistent live half-window preview.
struct WelcomeStepView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var localizationManager = LocalizationManager.shared

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Choose your language")
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(colors.textPrimary)

                Text("You can switch your display language anytime in Settings")
                    .font(.system(size: 13.5))
                    .foregroundStyle(colors.textSecondary)
            }

            OnboardingSegmentControl(
                items: AppLanguage.allCases,
                selection: $localizationManager.language,
                title: { $0.displayName }
            )
        }
        .multilineTextAlignment(.center)
    }
}
