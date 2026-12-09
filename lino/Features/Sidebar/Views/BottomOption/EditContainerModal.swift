import SwiftUI

struct EditContainerModal: View {
    let container: TabContainer
    let dismiss: () -> Void

    @Environment(\.theme) private var theme
    @EnvironmentObject var tabManager: TabManager

    @State private var name: String = ""
    @State private var emoji: String = ""
    @State private var isEmojiPickerOpen = false
    @State private var environmentSettings: SpaceEnvironmentSettings = SpaceEnvironmentSettings()

    var body: some View {
        // Outer frame
        VStack(alignment: .leading, spacing: 0) {
            // Inner content
            VStack(alignment: .leading, spacing: 0) {
                headerView
                containerForm

                IsolatedEnvironmentSection(settings: $environmentSettings)

                Spacer(minLength: 0)

                actionButtons
            }
            .frame(
                width: environmentSettings.isIsolationEnabled
                    ? max(ContainerConstants.UI.newContainerDialogWidth, 480)
                    : ContainerConstants.UI.newContainerDialogWidth,
                height: environmentSettings.isIsolationEnabled
                    ? ContainerConstants.UI.newContainerDialogHeight + 195
                    : ContainerConstants.UI.newContainerDialogHeight
            )
            .padding(12)
            .background(theme.popoverMutedBackground)
            .cornerRadius(11)
            .overlay {
                ConditionallyConcentricRectangle(cornerRadius: 11)
                    .stroke(theme.border, lineWidth: 0.5)
            }
        }
        .padding(3)
        .background(theme.popoverBackground)
        .cornerRadius(14)
        .shadow(color: .black.opacity(0.25), radius: 20, y: 8)
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: environmentSettings.isIsolationEnabled)
        .onAppear { setupInitialValues() }
    }

    private var headerView: some View {
        VStack(alignment: .leading, spacing: 16) {
            LinoIcons(icon: .spaceCards, size: .custom(48), color: theme.mutedForeground)
            VStack(alignment: .leading, spacing: 4) {
                Text("Edit Space")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(theme.foreground)
                Text("Update the name and icon")
                    .font(.system(size: 13))
                    .foregroundColor(theme.mutedForeground)
            }
        }
        .padding(.bottom, 20)
    }

    private var containerForm: some View {
        ContainerForm(
            name: $name,
            emoji: $emoji,
            isEmojiPickerOpen: $isEmojiPickerOpen,
            onSubmit: saveContainer,
            defaultEmoji: ContainerConstants.defaultEmoji
        )
    }

    private var actionButtons: some View {
        HStack {
            LinoButton(label: "Cancel", variant: .secondary, keyboardShortcut: "esc", action: dismiss)
            Spacer()
            LinoButton(label: "Save", isDisabled: name.isEmpty, keyboardShortcut: "return", action: saveContainer)
        }
    }

    private func setupInitialValues() {
        name = container.name
        emoji = container.emoji
        environmentSettings = SettingsStore.shared.environmentSettings(for: container.id)
    }

    private func saveContainer() {
        guard !name.isEmpty else { return }

        let finalEmoji = emoji.isEmpty ? ContainerConstants.defaultEmoji : emoji
        container.isEphemeral = environmentSettings.isEphemeral
        tabManager.renameContainer(container, name: name, emoji: finalEmoji)
        SettingsStore.shared.setEnvironmentSettings(environmentSettings, for: container.id)
        SettingsStore.shared.notifySpaceEnvironmentSettingsChanged(for: container.id, reloadTabs: true)
        dismiss()
    }
}
