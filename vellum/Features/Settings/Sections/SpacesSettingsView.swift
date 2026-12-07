import SwiftData
import SwiftUI

// swiftlint:disable type_body_length large_tuple
struct SpacesSettingsView: View {
    private enum ClearDataAction: Hashable {
        case cache(UUID)
        case cookies(UUID)
        case history(UUID)
    }

    @Query var containers: [TabContainer]

    @ObservedObject private var settings = SettingsStore.shared
    @State private var searchService = SearchEngineService()
    @State private var selectedContainerId: UUID?
    @State private var completedClearActions: Set<ClearDataAction> = []
    @ObservedObject private var extensionManager = ExtensionManagerService.shared
    @Environment(\.modelContext) private var modelContext
    @Environment(\.theme) private var theme
    @EnvironmentObject private var toastManager: ToastManager

    private var selectedContainer: TabContainer? {
        containers.first { $0.id == selectedContainerId } ?? containers.first
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left spaces switcher
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(containers) { container in
                        SpacePickerSidebarItem(
                            container: container,
                            isSelected: selectedContainer?.id == container.id
                        ) {
                            withAnimation(.easeOut(duration: 0.14)) {
                                selectedContainerId = container.id
                            }
                        }
                    }
                }
                .padding(12)
            }
            .frame(width: 174)

            Rectangle()
                .fill(theme.foreground.opacity(0.07))
                .frame(width: 1)

            // Right details
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let container = selectedContainer {
                        SettingsCard(header: "Defaults") {
                            SettingsRow(title: "Search Engine") {
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { settings.defaultSearchEngineId(for: container.id) },
                                        set: { settings.setDefaultSearchEngineId($0, for: container.id) }
                                    )
                                ) {
                                    Text("Use Global Default").tag(nil as String?)
                                    Divider()
                                    ForEach(
                                        searchService.searchEngines.filter { !$0.isAIChat },
                                        id: \.name
                                    ) { engine in
                                        Text(engine.name).tag(Optional(engine.name))
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .fixedSize()
                            }

                            SettingsRow(title: "AI Chat") {
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { settings.defaultAIEngineId(for: container.id) },
                                        set: { settings.setDefaultAIEngineId($0, for: container.id) }
                                    )
                                ) {
                                    Text("Use Global Default").tag(nil as String?)
                                    Divider()
                                    ForEach(
                                        searchService.searchEngines.filter(\.isAIChat),
                                        id: \.name
                                    ) { engine in
                                        Text(engine.name).tag(Optional(engine.name))
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .fixedSize()
                            }

                            SettingsRow(title: "Auto Clear Tabs") {
                                Picker(
                                    "",
                                    selection: Binding(
                                        get: { settings.autoClearTabsAfter(for: container.id) },
                                        set: { settings.setAutoClearTabsAfter($0, for: container.id) }
                                    )
                                ) {
                                    ForEach(AutoClearTabsAfter.allCases) { value in
                                        Text(value.displayName).tag(value)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .fixedSize()
                            }
                        }

                        environmentSettingsCard(for: container)
                        privacySettingsCard(for: container)
                        adBlockingSettingsCard(for: container)

                        SettingsCard(header: "Clear Data", showDivider: false) {
                            HStack(spacing: 10) {
                                VellumButton(
                                    label: clearDataButtonTitle(
                                        for: .cache(container.id),
                                        defaultTitle: "Clear Cache",
                                        completedTitle: "Cache Cleared"
                                    ),
                                    variant: .secondary,
                                    size: .sm,
                                    isDisabled: completedClearActions.contains(.cache(container.id))
                                ) {
                                    PrivacyService.clearCache(container) {
                                        DispatchQueue.main.async {
                                            completedClearActions.insert(.cache(container.id))
                                            toastManager.show(L10n.string("Cache cleared"), icon: .system("trash"))
                                        }
                                    }
                                }

                                VellumButton(
                                    label: clearDataButtonTitle(
                                        for: .cookies(container.id),
                                        defaultTitle: "Clear Cookies",
                                        completedTitle: "Cookies Cleared"
                                    ),
                                    variant: .secondary,
                                    size: .sm,
                                    isDisabled: completedClearActions.contains(.cookies(container.id))
                                ) {
                                    PrivacyService.clearCookies(container) {
                                        DispatchQueue.main.async {
                                            completedClearActions.insert(.cookies(container.id))
                                            toastManager.show(L10n.string("Cookies cleared"), icon: .system("trash"))
                                        }
                                    }
                                }

                                VellumButton(
                                    label: clearDataButtonTitle(
                                        for: .history(container.id),
                                        defaultTitle: "Clear History",
                                        completedTitle: "History Cleared"
                                    ),
                                    variant: .secondary,
                                    size: .sm,
                                    isDisabled: completedClearActions.contains(.history(container.id))
                                ) {
                                    if clearHistory(for: container) {
                                        completedClearActions.insert(.history(container.id))
                                        toastManager.show(L10n.string("History cleared"), icon: .system("trash"))
                                    }
                                }
                            }
                            .padding(.top, 4)
                        }

                    } else {
                        Text("No spaces found")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .onAppear {
            if selectedContainerId == nil { selectedContainerId = containers.first?.id }
        }
    }

    private func clearHistory(for container: TabContainer) -> Bool {
        let containerId = container.id
        let descriptor = FetchDescriptor<History>(
            predicate: #Predicate { $0.container?.id == containerId }
        )

        do {
            let histories = try modelContext.fetch(descriptor)
            for history in histories {
                modelContext.delete(history)
            }
            try modelContext.save()
            return true
        } catch {
            print("Failed to clear history for container \(container.id): \(error.localizedDescription)")
            return false
        }
    }

    @ViewBuilder
    private func environmentSettingsCard(for container: TabContainer) -> some View {
        let envBinding = Binding<SpaceEnvironmentSettings>(
            get: { settings.environmentSettings(for: container.id) },
            set: { newValue in
                if container.isEphemeral != newValue.isEphemeral {
                    container.isEphemeral = newValue.isEphemeral
                    try? modelContext.save()
                }
                settings.setEnvironmentSettings(newValue, for: container.id)
                settings.notifySpaceEnvironmentSettingsChanged(for: container.id)
            }
        )

        SettingsCard(header: "Environment & Proxy") {
            SettingsToggleRow(
                title: L10n.string("Enable independent environment & proxy"),
                subtitle: L10n.format(
                    "Isolate hardware profile, network proxy, timezone, language, and fonts so websites see %@ as a separate Mac.",
                    container.name
                ),
                isLocalized: false,
                isOn: Binding(
                    get: { envBinding.wrappedValue.isIsolationEnabled },
                    set: { enabled in
                        var updated = envBinding.wrappedValue
                        updated.isIsolationEnabled = enabled
                        envBinding.wrappedValue = updated
                    }
                )
            )

            if envBinding.wrappedValue.isIsolationEnabled {
                SpaceEnvironmentEditorView(settings: envBinding)
                    .padding(.top, 4)
            }
        }
    }

    private func clearDataButtonTitle(
        for action: ClearDataAction,
        defaultTitle: String,
        completedTitle: String
    ) -> String {
        completedClearActions.contains(action) ? completedTitle : defaultTitle
    }

    private func privacySettingsCard(for container: TabContainer) -> some View {
        SettingsCard(header: "Privacy") {
            SettingsToggleRow(
                title: "Block third-party trackers",
                isOn: privacyBinding(for: container, keyPath: \.blockThirdPartyTrackers)
            )

            SettingsToggleRow(
                title: "Block fingerprinting",
                subtitle: "Reduces browser and device fingerprint surface for this space. This does not block cookies or other storage by itself.",
                isOn: privacyBinding(for: container, keyPath: \.blockFingerprinting)
            )

            SettingsRow(title: "Cookies") {
                Picker("", selection: privacyBinding(for: container, keyPath: \.cookiesPolicy)) {
                    ForEach(CookiesPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    @ViewBuilder
    private func adBlockingSettingsCard(for container: TabContainer) -> some View {
        SettingsCard(header: "Ad Blocking") {
            SettingsToggleRow(
                title: "Enable Ad Blocking (uBlock Origin Lite)",
                subtitle: "Powered by Chromium's native Manifest V3 declarativeNetRequest engine via bundled uBlock Origin Lite. Applies globally after restart.",
                isOn: Binding(
                    get: {
                        extensionManager.builtInUBOL?.isEnabled
                            ?? settings.privacySettings(for: container.id).adBlock.enabled
                    },
                    set: { newValue in
                        var updatedSettings = settings.privacySettings(for: container.id)
                        updatedSettings.adBlock.enabled = newValue
                        settings.setPrivacySettings(updatedSettings, for: container.id)
                        extensionManager.setBuiltInAdBlockerEnabled(newValue)
                        settings.notifySpacePrivacySettingsChanged(for: container.id)
                    }
                )
            )

            if extensionManager.requiresRestartToApply {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(theme.accent)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Restart required to apply ad blocker changes")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.foreground)
                        Text("uBlock Origin Lite applies globally when Vellum restarts.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedForeground)
                    }

                    Spacer()

                    VellumButton(label: "Relaunch Vellum", variant: .secondary, size: .sm) {
                        extensionManager.relaunchApplication()
                    }
                }
                .padding(12)
                .background(theme.accent.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(theme.accent.opacity(0.25), lineWidth: 1)
                )
            }

            SettingsRow(
                title: "Chrome Extensions",
                subtitle: "Manage uBlock Origin Lite and local Chrome extensions in Settings → Extensions."
            ) {
                VellumButton(label: "Open Extensions", variant: .outline, size: .sm) {
                    UserDefaults.standard.set(SettingsTab.extensions.rawValue, forKey: SettingsContentView.selectedTabDefaultsKey)
                }
            }
        }
    }

    private func privacyBinding<Value>(
        for container: TabContainer,
        keyPath: WritableKeyPath<SpacePrivacySettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: {
                settings.privacySettings(for: container.id)[keyPath: keyPath]
            },
            set: { newValue in
                var updatedSettings = settings.privacySettings(for: container.id)
                updatedSettings[keyPath: keyPath] = newValue
                settings.setPrivacySettings(updatedSettings, for: container.id)
                settings.notifySpacePrivacySettingsChanged(for: container.id)
            }
        )
    }
}

private struct SpacePickerSidebarItem: View {
    let container: TabContainer
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(container.emoji)
                    .font(.system(size: 14))

                Text(container.name)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? theme.foreground : theme.mutedForeground)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? theme.invertedSolidWindowBackgroundColor.opacity(0.10)
                            : (isHovered ? theme.invertedSolidWindowBackgroundColor.opacity(0.05) : Color.clear)
                    )
            )
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// swiftlint:enable type_body_length large_tuple
