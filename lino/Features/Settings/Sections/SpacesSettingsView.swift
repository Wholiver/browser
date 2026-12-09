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
    @ObservedObject private var adBlockEngine = AdBlockEngine.shared
    @State private var searchService = SearchEngineService()
    @State private var selectedContainerId: UUID?
    @State private var completedClearActions: Set<ClearDataAction> = []
    @State private var newAllowedDomainInput: String = ""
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
                                LinoButton(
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

                                LinoButton(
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

                                LinoButton(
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
        let batchSize = 400
        do {
            while true {
                var descriptor = FetchDescriptor<History>(
                    predicate: #Predicate { $0.container?.id == containerId }
                )
                descriptor.fetchLimit = batchSize
                let batch = try modelContext.fetch(descriptor)
                if batch.isEmpty { break }
                for history in batch {
                    modelContext.delete(history)
                }
                try modelContext.save()
            }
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
        let privacy = settings.privacySettings(for: container.id)
        let activeRules = adBlockEngine.activeRuleCount(for: privacy)

        SettingsCard(header: "Ad Blocking") {
            SettingsToggleRow(
                title: "Enable Ad Blocking",
                subtitle: "High-speed native WebKit blocker with scriptlets and cosmetic filtering.",
                isOn: privacyBinding(for: container, keyPath: \.adBlock.enabled)
            )

            if privacy.adBlock.enabled {
                SettingsToggleRow(
                    title: "Block trackers & analytics",
                    subtitle: "AdGuard Tracking Protection and EasyPrivacy.",
                    isOn: privacyBinding(for: container, keyPath: \.blockThirdPartyTrackers)
                )

                SettingsToggleRow(
                    title: "Chinese regional filters",
                    subtitle: "AdGuard Chinese and EasyList China.",
                    isOn: privacyBinding(for: container, keyPath: \.adBlock.blockRegional)
                )

                SettingsToggleRow(
                    title: "Block annoyances & cookie popups",
                    subtitle: "Hides cookie consent banners, overlays, and social widgets.",
                    isOn: privacyBinding(for: container, keyPath: \.adBlock.blockAnnoyances)
                )

                SettingsRow(title: "Filter Lists") {
                    HStack(spacing: 10) {
                        VStack(alignment: .trailing, spacing: 1) {
                            if activeRules > 0 {
                                Text("\(activeRules.formatted()) rules")
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.mutedForeground)
                                    .monospacedDigit()
                            }
                            if let lastUpdated = adBlockEngine.lastUpdated {
                                Text("Updated \(lastUpdated, style: .relative) ago")
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.mutedForeground.opacity(0.8))
                            }
                        }

                        if adBlockEngine.isUpdating {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            LinoButton(
                                label: "Update Now",
                                variant: .secondary,
                                size: .sm
                            ) {
                                Task {
                                    await adBlockEngine.updateFilters(force: true)
                                }
                            }
                        }
                    }
                }

                allowedDomainsSection(for: container, allowedDomains: privacy.adBlock.allowedDomains)
            }
        }
    }

    @ViewBuilder
    private func allowedDomainsSection(for container: TabContainer, allowedDomains: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Allowed Sites (Paused in this Space)")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.foreground)

            HStack(spacing: 8) {
                TextField("example.com", text: $newAllowedDomainInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5))
                    .onSubmit {
                        addAllowedDomain(for: container)
                    }

                LinoButton(
                    label: "Add",
                    variant: .secondary,
                    size: .sm,
                    isDisabled: SpaceAdBlockSettings.normalizeDomain(newAllowedDomainInput) == nil
                ) {
                    addAllowedDomain(for: container)
                }
            }

            if allowedDomains.isEmpty {
                Text("No sites paused in this Space.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedForeground)
            } else {
                VStack(spacing: 4) {
                    ForEach(allowedDomains, id: \.self) { domain in
                        HStack {
                            Text(domain)
                                .font(.system(size: 12))
                                .foregroundStyle(theme.foreground)
                            Spacer()
                            Button {
                                settings.setAdBlockDomainAllowed(false, host: domain, for: container.id, reloadTabs: false)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.mutedForeground)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(theme.foreground.opacity(0.05))
                        )
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private func addAllowedDomain(for container: TabContainer) {
        guard let normalized = SpaceAdBlockSettings.normalizeDomain(newAllowedDomainInput) else { return }
        settings.setAdBlockDomainAllowed(true, host: normalized, for: container.id, reloadTabs: false)
        newAllowedDomainInput = ""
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
