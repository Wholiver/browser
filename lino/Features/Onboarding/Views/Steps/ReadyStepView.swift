import SwiftUI

struct ReadyStepView: View {
    @ObservedObject var viewModel: OnboardingViewModel
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var defaultBrowserManager = DefaultBrowserManager.shared

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 5) {
                Text("Ready to browse")
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(colors.textPrimary)

                Text("You can update any of these preferences anytime in Settings")
                    .font(.system(size: 13.5))
                    .foregroundStyle(colors.textSecondary)
            }

            defaultBrowserBar
        }
    }

    private var defaultBrowserBar: some View {
        let isDefault = defaultBrowserManager.isDefault
        let titleText = isDefault
            ? L10n.string("Lino is your default browser")
            : L10n.string("Make Lino your default browser")
        let subtitleText = isDefault
            ? L10n.string("Links clicked in other apps open directly in Lino")
            : L10n.string("Open links from Mail, Messages, and other apps in Lino")

        return Button {
            guard !isDefault else { return }
            performHapticFeedback(pattern: .generic)
            DefaultBrowserManager.requestSetAsDefault()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isDefault ? "checkmark.circle.fill" : "safari")
                    .font(.system(size: 16))
                    .foregroundStyle(isDefault ? colors.positive : colors.textSecondary)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(colors.textPrimary)
                    Text(subtitleText)
                        .font(.system(size: 12))
                        .foregroundStyle(colors.textSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                if !isDefault {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(colors.textMuted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(maxWidth: 560)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 11, style: .continuous)
                    .fill(colors.surface)
            )
            .overlay(
                ConditionallyConcentricRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(colors.hairline, lineWidth: 1)
            )
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(SubtlePressStyle())
        .disabled(isDefault)
        .accessibilityLabel(titleText)
    }
}
