import SwiftData
import SwiftUI

struct PasswordsSettingsView: View {
    @Environment(\.theme) private var theme
    @Query(sort: \TabContainer.lastAccessedAt, order: .reverse) var containers: [TabContainer]

    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var passwordManager = PasswordManagerService.shared
    private let providers = PasswordManagerProviderRegistry.shared

    @State private var searchText = ""
    @State private var isUnlocked = false
    @State private var isAuthenticating = false
    @State private var spaceFilter: PasswordSpaceFilter = .all
    @State private var hasInitializedSpaceFilter = false
    @State private var revealedPasswordIDs: [String: String] = [:]
    @State private var pendingDelete: SavedPasswordSummary?
    @State private var editorMode: PasswordEditorMode?
    @State private var transferStatusTitle: String?
    @State private var transferStatusMessage: String?

    private var selectedProvider: PasswordManagerProviderDescriptor {
        providers.descriptor(for: settings.passwordManagerProvider)
    }

    private var activeContainerIDForWrite: UUID? {
        spaceFilter.containerID ?? containers.first?.id
    }

    private var visibleEntries: [SavedPasswordSummary] {
        passwordManager.entries(for: spaceFilter.containerID)
    }

    private var filteredEntries: [SavedPasswordSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return visibleEntries }

        return visibleEntries.filter { entry in
            entry.host.localizedCaseInsensitiveContains(query)
                || entry.username.localizedCaseInsensitiveContains(query)
                || (entry.notes?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var suppressedHosts: [String] {
        settings.suppressedPasswordSavePromptHosts.sorted()
    }

    var body: some View {
        SettingsSection {
            passwordsOverview
            if !suppressedHosts.isEmpty {
                suppressedHostsSection
            }
            vaultSection
        }
        .onAppear {
            if !hasInitializedSpaceFilter {
                hasInitializedSpaceFilter = true
                if let firstID = containers.first?.id {
                    spaceFilter = .space(firstID)
                }
            }
            if passwordManager.hasActiveUnlockSession {
                isUnlocked = true
                passwordManager.refresh()
            }
        }
        .onChange(of: containers.map(\.id)) { _, containerIDs in
            if case let .space(selectedID) = spaceFilter, !containerIDs.contains(selectedID) {
                spaceFilter = containerIDs.first.map(PasswordSpaceFilter.space) ?? .all
            }
        }
        .onDisappear {
            searchText = ""
            revealedPasswordIDs.removeAll()
        }
        .sheet(item: $editorMode) { mode in
            PasswordEditorSheet(
                mode: mode,
                containers: containers,
                onSaved: {
                    revealedPasswordIDs.removeAll()
                }
            )
            .environment(\.locale, LocalizationManager.shared.locale)
            .withTheme()
        }
        .alert(
            transferStatusTitle ?? "",
            isPresented: Binding(
                get: { transferStatusTitle != nil },
                set: { if !$0 { transferStatusTitle = nil; transferStatusMessage = nil } }
            )
        ) {
            Button(L10n.string("OK"), role: .cancel) {
                transferStatusTitle = nil
                transferStatusMessage = nil
            }
        } message: {
            if let transferStatusMessage {
                Text(transferStatusMessage)
            }
        }
        .alert("Delete saved password?", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let pendingDelete {
                    do {
                        try passwordManager.delete(pendingDelete)
                    } catch {
                        transferStatusTitle = L10n.string("Delete Failed")
                        transferStatusMessage = error.localizedDescription
                    }
                }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDelete = nil
            }
        } message: {
            if let pendingDelete {
                Text("Remove the saved credential for \(pendingDelete.displayUsername) on \(pendingDelete.host)?")
            }
        }
    }

    private var passwordsOverview: some View {
        SettingsCard {
            SettingsRow(
                title: L10n.string("Password manager"),
                subtitle: L10n.string(selectedProvider.summary),
                isLocalized: false
            ) {
                Picker("", selection: $settings.passwordManagerProvider) {
                    ForEach(providers.providers) { provider in
                        Text(L10n.string(provider.title)).tag(provider.kind)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }

            SettingsToggleRow(
                title: "Enable password manager",
                isOn: $settings.passwordsEnabled
            )

            if settings.passwordsEnabled {
                SettingsToggleRow(
                    title: "Autofill on login forms",
                    isOn: $settings.passwordAutofillEnabled
                )

                if settings.passwordAutofillEnabled, selectedProvider.usesBuiltInOverlay {
                    SettingsToggleRow(
                        title: "Auto-submit after autofill",
                        isOn: $settings.passwordAutofillSubmitEnabled
                    )
                }

                if selectedProvider.usesBuiltInVault {
                    SettingsToggleRow(
                        title: "Prompt to save passwords",
                        isOn: $settings.passwordSavePromptsEnabled
                    )
                }
            }

            if !selectedProvider.isAvailable {
                Text("\(L10n.string(selectedProvider.title)) is not yet integrated.")
                    .font(.caption)
                    .foregroundStyle(theme.mutedForeground)
            }
        }
    }

    private var suppressedHostsSection: some View {
        SettingsCard(showDivider: false) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("Never Save Sites"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.foreground)
                    Text(L10n.string("Lino will not prompt to save passwords on these sites."))
                        .font(.caption)
                        .foregroundStyle(theme.mutedForeground)
                }

                VStack(spacing: 0) {
                    ForEach(suppressedHosts, id: \.self) { host in
                        HStack {
                            SiteFaviconView(host: host, size: 16, cornerRadius: 4)
                            Text(host)
                                .font(.subheadline)
                            Spacer()
                            Button {
                                settings.allowPasswordSavePrompts(for: host)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(L10n.string("Allow save prompts on this site"))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)

                        if host != suppressedHosts.last {
                            Divider()
                        }
                    }
                }
                .background(Color(.controlBackgroundColor).opacity(0.45))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(.separatorColor).opacity(0.45), lineWidth: 1)
                }
            }
        }
    }

    private var vaultSection: some View {
        SettingsCard(showDivider: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectedProvider.usesBuiltInVault ? L10n.string("Saved Credentials") : L10n.string(selectedProvider.title))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.foreground)
                        if selectedProvider.usesBuiltInVault, isUnlocked {
                            Text(visibleEntries.count == 1 ? L10n.string("1 item") : L10n.format("%lld items", visibleEntries.count))
                                .font(.caption)
                                .foregroundStyle(theme.mutedForeground)
                        }
                    }

                    Spacer()

                    if selectedProvider.usesBuiltInVault, isUnlocked {
                        LinoButton(label: "Add", variant: .secondary, size: .sm) {
                            editorMode = .add(defaultContainerID: activeContainerIDForWrite)
                        }

                        Menu {
                            Button(L10n.string("Import from CSV...")) {
                                importCSV()
                            }
                            Button(L10n.string("Export to CSV...")) {
                                exportCSV()
                            }
                            .disabled(visibleEntries.isEmpty)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.foreground)
                                .frame(width: 28, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(theme.mutedBackground.opacity(0.8))
                                )
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help(L10n.string("Import / Export"))

                        LinoButton(label: "Lock", variant: .secondary, size: .sm) {
                            lockVault()
                        }
                    }
                }

                if !selectedProvider.usesBuiltInVault {
                    emptyState(message: L10n.format("%@ integration coming soon.", L10n.string(selectedProvider.title)))
                } else if containers.isEmpty {
                    emptyState(message: L10n.string("Create a space to start storing passwords."))
                } else if isUnlocked {
                    HStack(spacing: 10) {
                        LinoInput(
                            text: $searchText,
                            placeholder: "Search saved passwords",
                            size: .sm,
                            leadingIcon: "magnifyingglass"
                        )

                        Picker("", selection: $spaceFilter) {
                            Text(L10n.string("All Spaces")).tag(PasswordSpaceFilter.all)
                            Divider()
                            ForEach(containers) { item in
                                Text(containerLabel(for: item)).tag(PasswordSpaceFilter.space(item.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                    }

                    if filteredEntries.isEmpty {
                        emptyState(message: searchText
                            .isEmpty ? L10n.string("No saved passwords yet.") : L10n.string("No saved passwords match that search."))
                    } else {
                        passwordsTable
                    }
                } else {
                    lockedVaultState
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var lockedVaultState: some View {
        VStack(spacing: 12) {
            Image(systemName: passwordManager.canUseBiometricAuthentication() ? "touchid" : "lock")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(theme.foreground.opacity(0.32))

            VStack(spacing: 4) {
                Text("Passwords Are Locked")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.foreground)

                Text("Authenticate to view saved passwords.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedForeground)
            }

            LinoButton(
                label: isAuthenticating ? L10n.string("Unlocking...") : L10n.string("Unlock Passwords"),
                variant: .secondary,
                size: .sm,
                isDisabled: isAuthenticating
            ) {
                unlockVault()
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, minHeight: 220, alignment: .center)
    }

    private var passwordsTable: some View {
        GeometryReader { geometry in
            let contentWidth = max(minimumTableContentWidth, geometry.size.width)
            let actionsColumnWidth = max(84, contentWidth - 784)

            ScrollView(.horizontal, showsIndicators: true) {
                VStack(spacing: 0) {
                    passwordTableHeader(actionsColumnWidth: actionsColumnWidth)

                    Divider()
                        .overlay(Color(.separatorColor).opacity(0.7))

                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(filteredEntries, id: \.id) { entry in
                                passwordTableRow(entry, actionsColumnWidth: actionsColumnWidth)

                                if entry.id != filteredEntries.last?.id {
                                    Divider()
                                        .overlay(Color(.separatorColor).opacity(0.45))
                                        .padding(.leading, 12)
                                }
                            }
                        }
                    }
                }
                .frame(width: contentWidth, alignment: .leading)
            }
            .background(Color(.controlBackgroundColor).opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color(.separatorColor).opacity(0.55), lineWidth: 1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
    }

    private var minimumTableContentWidth: CGFloat {
        868
    }

    private var tableLeadingInset: CGFloat {
        10
    }

    private var tableTrailingInset: CGFloat {
        14
    }

    private func passwordTableHeader(actionsColumnWidth: CGFloat) -> some View {
        HStack(spacing: 12) {
            tableHeaderCell(L10n.string("Site"), width: 260, alignment: .leading)
            tableHeaderCell(L10n.string("Username"), width: 220, alignment: .leading)
            tableHeaderCell(L10n.string("Password"), width: 240, alignment: .leading)
            tableHeaderCell(L10n.string("Actions"), width: actionsColumnWidth, alignment: .leading)
        }
        .padding(.leading, tableLeadingInset)
        .padding(.trailing, tableTrailingInset)
        .padding(.vertical, 12)
        .background(Color(.controlBackgroundColor).opacity(0.3))
    }

    private func passwordTableRow(_ entry: SavedPasswordSummary, actionsColumnWidth: CGFloat) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                SiteFaviconView(host: entry.host, size: 20, cornerRadius: 5)

                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.host)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if let subtitle = siteSubtitle(for: entry) {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: 260, alignment: .leading)

            HStack(spacing: 6) {
                Text(entry.displayUsername)
                    .font(.subheadline)
                    .foregroundStyle(entry.username.isEmpty ? .secondary : .primary)
                    .lineLimit(1)

                copyActionButton(help: L10n.string("Copy username")) {
                    passwordManager.copyToPasteboard(entry.username)
                }
            }
            .frame(width: 220, alignment: .leading)

            HStack(spacing: 6) {
                Text(revealedPasswordIDs[entry.id] ?? "••••••••••••")
                    .font(.system(.subheadline, design: .monospaced))
                    .lineLimit(1)

                Button {
                    toggleReveal(entry)
                } label: {
                    Image(systemName: revealedPasswordIDs[entry.id] == nil ? "eye" : "eye.slash")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.plain)
                .help(revealedPasswordIDs[entry.id] == nil ? L10n.string("Reveal password") : L10n.string("Hide password"))

                copyActionButton(help: L10n.string("Copy password")) {
                    copyPassword(entry)
                }
            }
            .frame(width: 240, alignment: .leading)

            HStack(spacing: 12) {
                Button {
                    editEntry(entry)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.string("Edit Password"))

                Button(role: .destructive) {
                    pendingDelete = entry
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.plain)
                .help(L10n.string("Delete saved password"))
            }
            .frame(width: actionsColumnWidth, alignment: .leading)
        }
        .padding(.leading, tableLeadingInset)
        .padding(.trailing, tableTrailingInset)
        .padding(.vertical, 12)
    }

    private func siteSubtitle(for entry: SavedPasswordSummary) -> String? {
        if spaceFilter == .all,
           let containerID = entry.containerID,
           let container = containers.first(where: { $0.id == containerID })
        {
            return "\(container.emoji) \(container.name)"
        }
        return entry.origin
    }

    private func tableHeaderCell(_ title: String, width: CGFloat, alignment: Alignment) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: width, alignment: alignment)
    }

    private func copyActionButton(help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LinoIcons(
                icon: .copy,
                size: .custom(14),
                color: .secondary
            )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func emptyState(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .foregroundStyle(.secondary)
            if let lastErrorMessage = passwordManager.lastErrorMessage {
                Text(lastErrorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .center)
    }

    private func unlockVault() {
        isAuthenticating = true
        Task {
            let authenticated = await passwordManager.authenticate(reason: L10n.string("Unlock your saved passwords in Lino"))
            await MainActor.run {
                isUnlocked = authenticated
                isAuthenticating = false
                if authenticated {
                    passwordManager.refresh()
                }
            }
        }
    }

    private func lockVault() {
        passwordManager.lockSession()
        isUnlocked = false
        isAuthenticating = false
        searchText = ""
        revealedPasswordIDs.removeAll()
    }

    private func toggleReveal(_ entry: SavedPasswordSummary) {
        if revealedPasswordIDs[entry.id] != nil {
            revealedPasswordIDs[entry.id] = nil
            return
        }

        if let password = try? passwordManager.revealPassword(for: entry) {
            revealedPasswordIDs[entry.id] = password
        }
    }

    private func copyPassword(_ entry: SavedPasswordSummary) {
        if let password = try? passwordManager.revealPassword(for: entry) {
            passwordManager.copySensitiveToPasteboard(password)
        }
    }

    private func editEntry(_ entry: SavedPasswordSummary) {
        let currentPassword = (try? passwordManager.revealPassword(for: entry)) ?? ""
        editorMode = .edit(entry: entry, initialPassword: currentPassword)
    }

    private func importCSV() {
        PasswordCSVTransferHelper.importCSV(into: activeContainerIDForWrite) { result in
            switch result {
            case let .success(summary):
                transferStatusTitle = L10n.string("Import Complete")
                transferStatusMessage = L10n.format(
                    "Added %lld, updated %lld, skipped %lld.",
                    summary.addedCount,
                    summary.updatedCount,
                    summary.skippedCount
                )
            case let .failure(error):
                transferStatusTitle = L10n.string("Import Failed")
                transferStatusMessage = error.localizedDescription
            }
        }
    }

    private func exportCSV() {
        PasswordCSVTransferHelper.exportCSV(for: spaceFilter.containerID) { result in
            switch result {
            case let .success(url):
                transferStatusTitle = L10n.string("Export Complete")
                transferStatusMessage = L10n.format("Saved passwords exported to %@.", url.lastPathComponent)
            case let .failure(error):
                transferStatusTitle = L10n.string("Export Failed")
                transferStatusMessage = error.localizedDescription
            }
        }
    }

    private func containerLabel(for container: TabContainer) -> String {
        "\(container.emoji) \(container.name)"
    }
}
