import SwiftUI

struct SpaceEnvironmentEditorView: View {
    @Binding var settings: SpaceEnvironmentSettings
    @ObservedObject var store = SettingsStore.shared

    @State private var isTestingConnection = false
    @State private var connectionResult: ProxyConnectionTestResult?
    @State private var connectionError: String?
    @State private var showProxyManager = false
    @State private var connectionTestTask: Task<Void, Never>?

    @Environment(\.theme) private var theme

    private var proxyStatusSubtitle: String? {
        if let result = connectionResult {
            return "\(result.exitIP) (\(result.countryCode ?? "?"))"
                + (result.timezone.map { " · \($0)" } ?? "")
                + " · \(result.latencyMs)ms"
        }
        return connectionError
    }

    private var connectionButtonTint: Color? {
        if connectionResult != nil {
            return .green
        }
        if connectionError != nil {
            return theme.destructive
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsRow(title: "Mac Hardware") {
                Picker("", selection: $settings.devicePresetId) {
                    ForEach(MacDevicePreset.allPresets) { preset in
                        Text(preset.displayName).tag(preset.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }

            SettingsRow(
                title: L10n.string("Proxy Mode"),
                subtitle: proxyStatusSubtitle,
                isLocalized: false
            ) {
                HStack(spacing: 6) {
                    Picker("", selection: proxyModeSelection) {
                        Text("System Proxy").tag(ProxyModeTag.system)
                        Text("Direct (Normal)").tag(ProxyModeTag.directNormal)
                        Text("Direct (Bypass System & TUN)").tag(ProxyModeTag.directBypass)
                        let chainProfiles = store.savedProxies.filter { profile in
                            if profile.preHop != nil {
                                return true
                            }
                            return !allSubscriptionNodes.contains { $0.id == profile.primaryNode.id }
                        }
                        if !chainProfiles.isEmpty {
                            Divider()
                            ForEach(chainProfiles) { profile in
                                Text(proxyProfileMenuTitle(profile))
                                    .tag(ProxyModeTag.saved(profile.id))
                            }
                        }
                        if !allSubscriptionNodes.isEmpty {
                            Divider()
                            ForEach(allSubscriptionNodes) { node in
                                Text(L10n.format("Node: %@", node.name)).tag(ProxyModeTag.node(node))
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .truncationMode(.tail)
                    .layoutPriority(-1)

                    if isTestingConnection {
                        ProgressView()
                            .scaleEffect(0.55)
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(theme.mutedBackground.opacity(0.45))
                            )
                            .fixedSize()
                            .layoutPriority(1)
                    } else {
                        SettingsInlineIconButton(
                            systemName: "antenna.radiowaves.left.and.right",
                            helpText: "Test Connection",
                            tint: connectionButtonTint
                        ) {
                            runConnectionTest()
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(theme.mutedBackground.opacity(0.45))
                        )
                        .fixedSize()
                        .layoutPriority(1)
                    }

                    LinoButton(label: "Manage...", variant: .secondary, size: .sm) {
                        showProxyManager = true
                    }
                    .fixedSize()
                    .layoutPriority(1)
                }
            }

            SettingsRow(title: "Timezone") {
                Picker("", selection: timezoneSelection) {
                    Text("Follow Proxy").tag(TimezoneSelectionTag.followProxy)
                    Text("System Default").tag(TimezoneSelectionTag.system)
                    Divider()
                    Text("America/New_York").tag(TimezoneSelectionTag.custom("America/New_York"))
                    Text("America/Los_Angeles").tag(TimezoneSelectionTag.custom("America/Los_Angeles"))
                    Text("Europe/London").tag(TimezoneSelectionTag.custom("Europe/London"))
                    Text("Europe/Berlin").tag(TimezoneSelectionTag.custom("Europe/Berlin"))
                    Text("Asia/Tokyo").tag(TimezoneSelectionTag.custom("Asia/Tokyo"))
                    Text("Asia/Singapore").tag(TimezoneSelectionTag.custom("Asia/Singapore"))
                    Text("Asia/Hong_Kong").tag(TimezoneSelectionTag.custom("Asia/Hong_Kong"))
                    Text("Asia/Shanghai").tag(TimezoneSelectionTag.custom("Asia/Shanghai"))
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }

            SettingsRow(title: "Language") {
                Picker("", selection: languageSelection) {
                    Text("Match Timezone").tag(LanguageSelectionTag.followTimezone)
                    Text("System Default").tag(LanguageSelectionTag.system)
                    Divider()
                    Text("English (US)").tag(LanguageSelectionTag.custom(["en-US", "en"]))
                    Text("English (UK)").tag(LanguageSelectionTag.custom(["en-GB", "en-US", "en"]))
                    Text("Japanese (ja-JP)").tag(LanguageSelectionTag.custom(["ja-JP", "ja", "en-US"]))
                    Text("Korean (ko-KR)").tag(LanguageSelectionTag.custom(["ko-KR", "ko", "en-US"]))
                    Text("Chinese Simplified (zh-CN)").tag(LanguageSelectionTag.custom(["zh-CN", "zh", "en-US"]))
                    Text("Chinese Traditional (zh-TW)").tag(LanguageSelectionTag.custom(["zh-TW", "zh-HK", "zh"]))
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }

            SettingsToggleRow(title: "Ephemeral space", isOn: $settings.isEphemeral)
            SettingsToggleRow(title: "Isolate system fonts", isOn: $settings.fontIsolationEnabled)
            SettingsToggleRow(title: "Prevent WebRTC IP leak", isOn: $settings.preventWebRTCLeak)
        }
        .sheet(isPresented: $showProxyManager) {
            ProxyManagementSheet()
        }
        .onAppear {
            if settings.isIsolationEnabled && settings.resolvedProxyTimezone == nil && connectionResult == nil && !isTestingConnection {
                runConnectionTest()
            }
        }
        .onChange(of: settings.proxyBinding) { _, _ in
            settings.resolvedProxyTimezone = nil
            settings.resolvedProxyCountryCode = nil
            connectionResult = nil
            connectionError = nil
            if settings.isIsolationEnabled {
                runConnectionTest()
            }
        }
        .onChange(of: settings.isIsolationEnabled) { _, enabled in
            if enabled && settings.resolvedProxyTimezone == nil && connectionResult == nil && !isTestingConnection {
                runConnectionTest()
            }
        }
    }

    // MARK: - Bindings & Helpers

    private var allSubscriptionNodes: [ProxyNode] {
        store.proxySubscriptions.flatMap(\.nodes)
    }

    private func proxyProfileMenuTitle(_ profile: SavedProxyProfile) -> String {
        if case .subscriptionNode(let preNode) = profile.preHop {
            return L10n.format("Chain: %@ (via %@)", profile.name, preNode.name)
        }
        return L10n.format("Saved: %@", profile.name)
    }

    private enum ProxyModeTag: Hashable {
        case system
        case directNormal
        case directBypass
        case saved(UUID)
        case node(ProxyNode)
    }

    private var proxyModeSelection: Binding<ProxyModeTag> {
        Binding(
            get: {
                switch settings.proxyBinding {
                case .system: return .system
                case .direct(let bypass): return bypass ? .directBypass : .directNormal
                case .savedProxy(let id): return .saved(id)
                case .node(let node): return .node(node)
                }
            },
            set: { tag in
                connectionResult = nil
                connectionError = nil
                switch tag {
                case .system: settings.proxyBinding = .system
                case .directNormal: settings.proxyBinding = .direct(bypassSystemProxy: false)
                case .directBypass: settings.proxyBinding = .direct(bypassSystemProxy: true)
                case .saved(let id): settings.proxyBinding = .savedProxy(id)
                case .node(let node): settings.proxyBinding = .node(node)
                }
            }
        )
    }

    private enum TimezoneSelectionTag: Hashable {
        case followProxy
        case system
        case custom(String)
    }

    private var timezoneSelection: Binding<TimezoneSelectionTag> {
        Binding(
            get: {
                switch settings.timezoneMode {
                case .followProxy: return .followProxy
                case .system: return .system
                case .custom(let tz): return .custom(tz)
                }
            },
            set: { tag in
                switch tag {
                case .followProxy: settings.timezoneMode = .followProxy
                case .system: settings.timezoneMode = .system
                case .custom(let tz): settings.timezoneMode = .custom(tz)
                }
            }
        )
    }

    private enum LanguageSelectionTag: Hashable {
        case followTimezone
        case system
        case custom([String])
    }

    private var languageSelection: Binding<LanguageSelectionTag> {
        Binding(
            get: {
                switch settings.languageMode {
                case .followTimezone: return .followTimezone
                case .system: return .system
                case .custom(let langs): return .custom(langs)
                }
            },
            set: { tag in
                switch tag {
                case .followTimezone: settings.languageMode = .followTimezone
                case .system: settings.languageMode = .system
                case .custom(let langs): settings.languageMode = .custom(langs)
                }
            }
        )
    }

    private func runConnectionTest() {
        connectionTestTask?.cancel()
        isTestingConnection = true
        connectionResult = nil
        connectionError = nil
        let binding = settings.proxyBinding
        let saved = store.savedProxies

        connectionTestTask = Task {
            let result = await SingBoxManager.shared.testConnection(
                for: binding,
                savedProxies: saved
            )
            await MainActor.run {
                guard !Task.isCancelled else { return }
                isTestingConnection = false
                if let result {
                    connectionResult = result
                    settings.resolvedProxyTimezone = result.timezone
                    settings.resolvedProxyCountryCode = result.countryCode
                } else {
                    connectionError = L10n.string("Connection failed")
                }
            }
        }
    }
}

struct IsolatedEnvironmentSection: View {
    @Binding var settings: SpaceEnvironmentSettings
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer.and.macbook")
                    .font(.system(size: 12))
                    .foregroundColor(theme.mutedForeground)
                Text("Isolated Environment")
                    .font(.system(size: 13))
                    .foregroundColor(theme.foreground)
                Spacer()
                Toggle(
                    "",
                    isOn: $settings.isIsolationEnabled.animation(
                        .spring(response: 0.28, dampingFraction: 0.88)
                    )
                )
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(theme.mutedBackground.opacity(0.6))
            .cornerRadius(8)
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(theme.border, lineWidth: 0.5)
            }
            .padding(.top, 10)

            SpaceEnvironmentEditorView(settings: $settings)
                .padding(.vertical, 8)
                .padding(.horizontal, 2)
                .frame(height: settings.isIsolationEnabled ? 275 : 0, alignment: .top)
                .opacity(settings.isIsolationEnabled ? 1 : 0)
                .clipped()
                .allowsHitTesting(settings.isIsolationEnabled)
                .padding(.top, settings.isIsolationEnabled ? 8 : 0)
                .padding(.bottom, settings.isIsolationEnabled ? 10 : 0)
        }
    }
}

struct ProxyManagementSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @ObservedObject private var store = SettingsStore.shared

    @State private var importInput = ""
    @State private var isImporting = false
    @State private var importError: String?
    @State private var searchQuery = ""
    @State private var isTestingBatch = false
    @State private var sortAscending = true
    @State private var batchTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                headerView

                importSection

                if !allNodes.isEmpty {
                    Rectangle()
                        .fill(theme.border.opacity(0.45))
                        .frame(height: 1)

                    toolbarSection
                }

                nodeListSection
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(theme.popoverMutedBackground)
            .cornerRadius(11)
            .overlay {
                ConditionallyConcentricRectangle(cornerRadius: 11)
                    .stroke(theme.border, lineWidth: 0.5)
            }
        }
        .padding(3)
        .frame(width: 680, height: 540)
        .background(theme.popoverBackground)
    }

    private var headerView: some View {
        HStack(alignment: .center) {
            Text("Subscriptions & Proxies")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(theme.foreground)

            Spacer()

            LinoButton(
                label: "Done",
                size: .sm,
                keyboardShortcut: "esc",
                action: {
                    batchTask?.cancel()
                    dismiss()
                }
            )
        }
    }

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                LinoInput(
                    text: $importInput,
                    placeholder: "Paste subscription URL, YAML path, or proxy link...",
                    size: .sm,
                    onSubmit: handleSmartImport
                )

                LinoButton(
                    label: "Import",
                    variant: .secondary,
                    size: .sm,
                    isDisabled: isImporting || importInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    isLoading: isImporting,
                    action: handleSmartImport
                )
            }

            if let err = importError {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.destructive)
            }
        }
    }

    private func handleSmartImport() {
        let trimmed = importInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let linkPrefixes = [
            "vless://", "vmess://", "trojan://", "ss://",
            "hy2://", "hysteria2://", "anytls://", "socks5://", "socks://"
        ]
        let lowercased = trimmed.lowercased()
        if linkPrefixes.contains(where: { lowercased.hasPrefix($0) }) {
            importRawLinks(trimmed)
        } else {
            importSubscription(trimmed)
        }
    }

    private var toolbarSection: some View {
        HStack(spacing: 8) {
            LinoInput(
                text: $searchQuery,
                placeholder: "Filter nodes...",
                size: .sm,
                leadingIcon: "magnifyingglass"
            )
            .frame(width: 220)

            Spacer()

            LinoButton(
                label: sortAscending ? "HTTPS Latency ↑" : "HTTPS Latency ↓",
                variant: .outline,
                size: .sm,
                action: { sortAscending.toggle() }
            )

            if isTestingBatch {
                LinoButton(
                    label: "Cancel Test",
                    variant: .secondary,
                    size: .sm,
                    action: {
                        batchTask?.cancel()
                        isTestingBatch = false
                    }
                )
            } else {
                LinoButton(
                    label: "Test Current List",
                    variant: .secondary,
                    size: .sm,
                    isDisabled: allNodes.isEmpty,
                    action: runBatchLatencyTest
                )
            }
        }
    }

    @ViewBuilder
    private var nodeListSection: some View {
        if store.savedProxies.isEmpty, store.proxySubscriptions.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "network")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(theme.mutedForeground.opacity(0.6))
                Text("No subscriptions or saved proxies yet")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.mutedForeground)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !store.savedProxies.isEmpty {
                        savedProfilesSection
                    }

                    ForEach(store.proxySubscriptions) { sub in
                        subscriptionSection(sub)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var savedProfilesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Saved Profiles (Two-Hop Chain Support)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.mutedForeground)
                .padding(.horizontal, 4)

            ForEach($store.savedProxies) { $profile in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(theme.foreground)
                        Text(
                            "\(profile.primaryNode.protocolType.rawValue.uppercased())"
                                + " • \(profile.primaryNode.server):\(profile.primaryNode.port)"
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedForeground)
                    }

                    Spacer()

                    Picker("Pre-Hop", selection: preHopSelection(for: $profile)) {
                        Text("No Pre-Hop (Direct)").tag(PreHopTag.none)
                        ForEach(allNodes) { node in
                            Text("Via: \(node.name)").tag(PreHopTag.node(node))
                        }
                    }
                    .frame(width: 200)

                    Button(role: .destructive) {
                        store.savedProxies.removeAll { $0.id == profile.id }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(theme.foreground.opacity(0.035))
                .clipShape(ConditionallyConcentricRectangle(cornerRadius: 9, style: .continuous))
            }
        }
    }

    private func subscriptionSection(_ sub: ProxySubscription) -> some View {
        let unsavedNodes = filteredAndSortedNodes(sub.nodes).filter { node in
            !store.savedProxies.contains { $0.primaryNode.id == node.id }
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(sub.name) (\(sub.nodes.count) nodes)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.mutedForeground)
                Spacer()
                Button(role: .destructive) {
                    store.proxySubscriptions.removeAll { $0.id == sub.id }
                } label: {
                    Text("Remove")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 4)

            ForEach(unsavedNodes) { node in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(theme.foreground)
                        Text(
                            "\(node.protocolType.rawValue.uppercased())"
                                + " • \(node.server):\(node.port)"
                        )
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedForeground)
                    }

                    Spacer()

                    latencyBadge(for: node.lastLatencyMs)

                    LinoButton(
                        label: "Save Profile",
                        variant: .secondary,
                        size: .sm,
                        action: {
                            let profile = SavedProxyProfile(name: node.name, primaryNode: node)
                            store.savedProxies.append(profile)
                        }
                    )
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(theme.foreground.opacity(0.035))
                .clipShape(ConditionallyConcentricRectangle(cornerRadius: 9, style: .continuous))
            }
        }
    }

    private var allNodes: [ProxyNode] {
        store.proxySubscriptions.flatMap(\.nodes)
    }

    private enum PreHopTag: Hashable {
        case none
        case node(ProxyNode)
    }

    private func preHopSelection(for profile: Binding<SavedProxyProfile>) -> Binding<PreHopTag> {
        Binding(
            get: {
                if case .subscriptionNode(let node) = profile.wrappedValue.preHop {
                    return .node(node)
                }
                return .none
            },
            set: { tag in
                switch tag {
                case .none:
                    profile.wrappedValue.preHop = nil
                case .node(let node):
                    profile.wrappedValue.preHop = .subscriptionNode(node)
                }
            }
        )
    }

    @ViewBuilder
    private func latencyBadge(for ms: Int?) -> some View {
        if let ms {
            if ms < 0 {
                Text("Failed")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                Text("\(ms) ms")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ms < 400 ? .green : .orange)
            }
        } else {
            Text("—")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func filteredAndSortedNodes(_ nodes: [ProxyNode]) -> [ProxyNode] {
        let filtered = searchQuery.isEmpty
            ? nodes
            : nodes.filter { $0.name.localizedCaseInsensitiveContains(searchQuery) }
        return filtered.sorted { a, b in
            let la = a.lastLatencyMs
            let lb = b.lastLatencyMs
            switch (la, lb) {
            case (.some(let x), .some(let y)):
                if x < 0 && y >= 0 { return false }
                if x >= 0 && y < 0 { return true }
                return sortAscending ? x < y : x > y
            case (.some(let x), .none):
                return x >= 0
            case (.none, .some(let y)):
                return y < 0
            case (.none, .none):
                return a.name < b.name
            }
        }
    }

    private func importSubscription(_ rawURL: String) {
        isImporting = true
        importError = nil
        let urlStr = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let nodes = try await ProxySubscriptionParser.fetchAndParse(urlString: urlStr)
                await MainActor.run {
                    let sub = ProxySubscription(
                        name: "Subscription \(store.proxySubscriptions.count + 1)",
                        sourceURL: urlStr,
                        isLocalFile: urlStr.hasPrefix("/") || urlStr.hasPrefix("file://"),
                        lastUpdated: Date(),
                        nodes: nodes
                    )
                    store.proxySubscriptions.append(sub)
                    importInput = ""
                    isImporting = false
                }
            } catch {
                await MainActor.run {
                    importError = error.localizedDescription
                    isImporting = false
                }
            }
        }
    }

    private func importRawLinks(_ rawLinks: String) {
        let nodes = ProxySubscriptionParser.parseContent(rawLinks)
        guard !nodes.isEmpty else {
            importError = "No valid proxy links found"
            return
        }
        importError = nil
        let sub = ProxySubscription(
            name: "Imported Links \(store.proxySubscriptions.count + 1)",
            sourceURL: "manual",
            lastUpdated: Date(),
            nodes: nodes
        )
        store.proxySubscriptions.append(sub)
        importInput = ""
    }

    private func runBatchLatencyTest() {
        batchTask?.cancel()
        isTestingBatch = true
        let subsSnapshot = store.proxySubscriptions
        let query = searchQuery
        let maxConcurrency = 6

        batchTask = Task {
            for subIndex in subsSnapshot.indices {
                if Task.isCancelled { break }
                let subId = subsSnapshot[subIndex].id
                let nodes = subsSnapshot[subIndex].nodes.filter {
                    query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                }
                guard !nodes.isEmpty else { continue }

                await withTaskGroup(of: (UUID, Int?).self) { group in
                    var nextIndex = 0
                    let initialCount = min(maxConcurrency, nodes.count)
                    while nextIndex < initialCount {
                        let node = nodes[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            let ms = await SingBoxManager.shared.testHTTPSLatency(for: node, timeout: 8.0)
                            return (node.id, ms)
                        }
                    }

                    for await (nodeId, ms) in group {
                        if Task.isCancelled {
                            group.cancelAll()
                            break
                        }
                        await MainActor.run {
                            if let sIdx = store.proxySubscriptions.firstIndex(where: { $0.id == subId }),
                               let nIdx = store.proxySubscriptions[sIdx].nodes.firstIndex(where: { $0.id == nodeId })
                            {
                                store.proxySubscriptions[sIdx].nodes[nIdx].lastLatencyMs = ms ?? -1
                            }
                        }
                        if nextIndex < nodes.count, !Task.isCancelled {
                            let node = nodes[nextIndex]
                            nextIndex += 1
                            group.addTask {
                                let ms = await SingBoxManager.shared.testHTTPSLatency(for: node, timeout: 8.0)
                                return (node.id, ms)
                            }
                        }
                    }
                }
            }
            await MainActor.run {
                isTestingBatch = false
            }
        }
    }
}
