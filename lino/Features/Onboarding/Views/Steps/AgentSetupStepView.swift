import AppKit
import SwiftUI

struct AgentSetupStepView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared
    @EnvironmentObject private var toastManager: ToastManager
    @State private var copiedPrompt = false

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    private var helperBinaryPath: String {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/lino-agent")
            .path
        if FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        return "/Applications/Lino.app/Contents/Helpers/lino-agent"
    }

    private var setupPromptText: String {
        L10n.format(
            "Run \"%@\" setup to install Lino Browser control for yourself, then let me know when it's ready.",
            helperBinaryPath
        )
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 5) {
                Text("Privacy and local AI")
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(colors.textPrimary)

                Text("Built-in content blocking and optional isolated control for local AI assistants")
                    .font(.system(size: 13))
                    .foregroundStyle(colors.textSecondary)
            }

            HStack(spacing: 12) {
                adBlockCard
                agentCard
            }
            .frame(maxWidth: 740)
        }
    }

    private var adBlockCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Ad Blocking")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(colors.textPrimary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { settings.adBlocking },
                    set: { newValue in
                        performHapticFeedback(pattern: .levelChange)
                        settings.adBlocking = newValue
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)
            }

            Text("Native WebKit content rules run locally without extensions")
                .font(.system(size: 12))
                .foregroundStyle(colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .frame(height: 112)
        .background(colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(colors.hairline, lineWidth: 1)
        )
    }

    private var agentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Allow AI Agents to control Lino")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { settings.agentInterfaceEnabled },
                    set: { newValue in
                        performHapticFeedback(pattern: .levelChange)
                        settings.agentInterfaceEnabled = newValue
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)
            }

            if settings.agentInterfaceEnabled {
                HStack(spacing: 8) {
                    agentModeMenu
                    Spacer(minLength: 4)
                    copySetupPromptButton
                }
            } else {
                Text("Lets local AI agents interact with pages in an isolated Space")
                    .font(.system(size: 12))
                    .foregroundStyle(colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .frame(height: 112)
        .background(colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(colors.hairline, lineWidth: 1)
        )
    }

    private var agentModeMenu: some View {
        let title: String = {
            switch settings.agentDefaultSpaceMode {
            case .ask:
                return L10n.string("Ask Every Time (Recommended)")
            case .active, .specific:
                return L10n.string("Follow Active Space")
            }
        }()

        return Menu {
            Button(L10n.string("Ask Every Time (Recommended)")) {
                settings.agentDefaultSpaceMode = .ask
            }
            Button(L10n.string("Follow Active Space")) {
                settings.agentDefaultSpaceMode = .active
            }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(colors.textMuted)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                    .fill(colors.recessed)
            )
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
    }

    private var copySetupPromptButton: some View {
        Button {
            performHapticFeedback(pattern: .generic)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(setupPromptText, forType: .string)
            toastManager.show(L10n.format("Copied %@", L10n.string("Setup Prompt")))
            copiedPrompt = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                copiedPrompt = false
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copiedPrompt ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(copiedPrompt ? L10n.string("Copied") : L10n.string("Copy Setup Prompt"))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(copiedPrompt ? colors.positive : colors.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                    .fill(colors.recessed)
            )
        }
        .buttonStyle(SubtlePressStyle())
        .help(L10n.string("Copy Setup Prompt"))
    }
}
