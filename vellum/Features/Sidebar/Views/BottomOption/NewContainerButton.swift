import AppKit
import SwiftUI

struct NewContainerButton: View {
    @State private var isHovering = false

    @Environment(\.theme) private var theme
    @EnvironmentObject var dialogManager: DialogManager
    @EnvironmentObject var tabManager: TabManager

    var body: some View {
        Button(action: {
            dialogManager.show { id in
                NewContainerDialog(dismiss: { dialogManager.dismiss(id: id) })
                    .environmentObject(tabManager)
            }
        }) {
            HStack {
                Image(systemName: "plus")
                    .frame(width: 12, height: 12)
                    .foregroundColor(.secondary)
            }
            .padding(8)
            .background(isHovering ? theme.invertedSolidWindowBackgroundColor.opacity(0.1) : .clear)
            .cornerRadius(8)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct NewContainerDialog: View {
    let dismiss: () -> Void

    @State private var name = ""
    @State private var emoji = ""
    @State private var isEmojiPickerOpen = false
    @State private var environmentSettings = SpaceEnvironmentSettings()

    @Environment(\.theme) private var theme
    @EnvironmentObject var tabManager: TabManager

    var body: some View {
        // Outer frame
        VStack(alignment: .leading, spacing: 0) {
            // Inner content
            VStack(alignment: .leading, spacing: 16) {
                // Icon
                VellumIcons(icon: .spaceCards, size: .custom(42), color: theme.mutedForeground)

                // Title
                Text("Create a new Space")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(theme.foreground)

                // Form section
                VStack(alignment: .leading, spacing: 8) {
                    Text("Choose a name and icon")
                        .font(.system(size: 13))
                        .foregroundColor(theme.mutedForeground)

                    ContainerForm(
                        name: $name,
                        emoji: $emoji,
                        isEmojiPickerOpen: $isEmojiPickerOpen,
                        onSubmit: createContainer,
                        defaultEmoji: ContainerConstants.defaultEmoji
                    )

                    // Info text
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 11))
                        Text("Spaces are an isolated profiles with their own history, passwords, configs, etc.")
                            .font(.system(size: 11))
                    }
                    .foregroundColor(theme.mutedForeground)

                    IsolatedEnvironmentSection(settings: $environmentSettings)
                }

                Spacer(minLength: 0)

                // Buttons
                HStack {
                    VellumButton(label: "Cancel", variant: .secondary, keyboardShortcut: "esc", action: dismiss)
                    Spacer()
                    VellumButton(
                        label: "Save",
                        isDisabled: name.isEmpty,
                        keyboardShortcut: "return",
                        action: createContainer
                    )
                }
            }
            .frame(
                width: environmentSettings.isIsolationEnabled
                    ? max(ContainerConstants.UI.newContainerDialogWidth, 480)
                    : ContainerConstants.UI.newContainerDialogWidth,
                height: environmentSettings.isIsolationEnabled
                    ? ContainerConstants.UI.newContainerDialogHeight + 225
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
    }

    private func createContainer() {
        guard !name.isEmpty else { return }
        let finalEmoji = emoji.isEmpty ? ContainerConstants.defaultEmoji : emoji
        let container = tabManager.createContainer(
            name: name,
            emoji: finalEmoji,
            isEphemeral: environmentSettings.isEphemeral
        )
        if environmentSettings.isIsolationEnabled {
            SettingsStore.shared.setEnvironmentSettings(environmentSettings, for: container.id)
            SettingsStore.shared.notifySpaceEnvironmentSettingsChanged(for: container.id)
        }
        dismiss()
    }
}
