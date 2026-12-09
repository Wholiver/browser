import AppKit
import SwiftUI

struct GeneralSettingsView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject var appearanceManager: AppearanceManager
    @EnvironmentObject var updateService: UpdateService
    @EnvironmentObject var localizationManager: LocalizationManager
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var defaultBrowserManager = DefaultBrowserManager.shared

    private func cleanLabel(_ key: String) -> String {
        L10n.string(key).trimmingCharacters(in: CharacterSet(charactersIn: ":："))
    }

    private var updateStatusSubtitle: String? {
        if let result = updateService.lastCheckResult {
            return result
        }
        if let lastCheck = updateService.lastCheckDate {
            return L10n.format("Last checked: %@", lastCheck.formatted(date: .abbreviated, time: .shortened))
        }
        return nil
    }

    var body: some View {
        SettingsSection {
            heroSection

            AppearanceSelector(selection: $appearanceManager.appearance)

            SettingsCard(header: "Language") {
                SettingsRow(
                    title: cleanLabel("Display language:"),
                    subtitle: L10n.string("Menu bar items update fully after restarting Lino."),
                    isLocalized: false
                ) {
                    Picker("", selection: $localizationManager.language) {
                        ForEach(AppLanguage.allCases) { language in
                            Text(language.displayName).tag(language)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
            }

            SettingsCard(header: "Tab Management") {
                SettingsRow(
                    title: cleanLabel("Suspend inactive tabs after:"),
                    isLocalized: false
                ) {
                    Picker("", selection: $settings.tabAliveTimeout) {
                        Text("1 hour").tag(TimeInterval(60 * 60))
                        Text("6 hours").tag(TimeInterval(6 * 60 * 60))
                        Text("12 hours").tag(TimeInterval(12 * 60 * 60))
                        Text("1 day").tag(TimeInterval(24 * 60 * 60))
                        Text("2 days").tag(TimeInterval(2 * 24 * 60 * 60))
                        Text("Never").tag(TimeInterval(365 * 24 * 60 * 60))
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                SettingsRow(
                    title: cleanLabel("Remove tabs after:"),
                    isLocalized: false
                ) {
                    Picker("", selection: $settings.tabRemovalTimeout) {
                        Text("1 hour").tag(TimeInterval(60 * 60))
                        Text("6 hours").tag(TimeInterval(6 * 60 * 60))
                        Text("12 hours").tag(TimeInterval(12 * 60 * 60))
                        Text("1 day").tag(TimeInterval(24 * 60 * 60))
                        Text("2 days").tag(TimeInterval(2 * 24 * 60 * 60))
                        Text("Never").tag(TimeInterval(365 * 24 * 60 * 60))
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                SettingsRow(
                    title: cleanLabel("Max recent tabs:"),
                    isLocalized: false
                ) {
                    Picker("", selection: $settings.maxRecentTabs) {
                        ForEach(1 ... 10, id: \.self) { num in
                            Text("\(num)").tag(num)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                SettingsToggleRow(
                    title: "Auto Picture-in-Picture on tab switch",
                    isOn: $settings.autoPiPEnabled
                )
            }

            SettingsCard(header: "Developer") {
                SettingsToggleRow(
                    title: "Enable Web Inspector (Developer Tools)",
                    isOn: $settings.webInspectorEnabled
                )
            }

            AgentSettingsView()

            SettingsCard(header: "Updates", showDivider: false) {
                SettingsToggleRow(
                    title: "Auto-check for updates",
                    isOn: $settings.autoUpdateEnabled
                )

                SettingsRow(
                    title: L10n.string("Check for Updates"),
                    subtitle: updateStatusSubtitle,
                    isLocalized: false
                ) {
                    HStack(spacing: 8) {
                        if updateService.isCheckingForUpdates {
                            ProgressView()
                                .scaleEffect(0.55)
                                .frame(width: 16, height: 16)
                        }

                        if updateService.updateAvailable {
                            Text("Update available!")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.accent)
                        }

                        LinoButton(
                            label: "Check for Updates",
                            variant: .secondary,
                            size: .sm,
                            isDisabled: updateService.isCheckingForUpdates
                        ) {
                            updateService.checkForUpdates()
                        }
                    }
                }
            }
        }
    }

    private var heroSection: some View {
        SettingsCard {
            HStack(alignment: .center, spacing: 14) {
                Image("lino-logo-plain")
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .foregroundStyle(theme.foreground.opacity(0.75))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("Lino Browser")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(theme.foreground)

                        Text(getAppVersion())
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(theme.mutedForeground)
                    }

                    Text("Fast, secure, and beautiful browser built for macOS")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedForeground)
                }

                Spacer(minLength: 12)

                if !defaultBrowserManager.isDefault {
                    LinoButton(label: "Set as Default", variant: .secondary, size: .sm) {
                        DefaultBrowserManager.requestSetAsDefault()
                    }
                }
            }
        }
    }

    private func getAppVersion() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L10n.string("Unknown")
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? L10n.string("Unknown")
        return "v\(version) (\(build))"
    }
}
