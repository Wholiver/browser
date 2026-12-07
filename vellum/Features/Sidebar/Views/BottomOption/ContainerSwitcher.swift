import SwiftData
import SwiftUI

struct ContainerSwitcher: View {
    let onContainerSelected: (TabContainer) -> Void

    @Environment(\.theme) private var theme
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var dialogManager: DialogManager
    @StateObject private var agentTracker = AgentActivityTracker.shared
    @Query var containers: [TabContainer]

    @State private var hoveredContainer: UUID?

    var body: some View {
        GeometryReader { geometry in
            let availableWidth = geometry.size.width
            let totalWidth =
                CGFloat(containers.count) * ContainerConstants.UI.normalButtonWidth + CGFloat(max(
                    0,
                    containers.count - 1
                ))
                * 2
            let isCompact = totalWidth > availableWidth

            HStack(alignment: .center, spacing: isCompact ? 4 : 2) {
                ForEach(containers, id: \.id) { container in
                    containerButton(for: container, isCompact: isCompact)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(0)
        }
        .padding(0)
        .frame(height: 28)
    }

    @ViewBuilder
    private func containerButton(for container: TabContainer, isCompact: Bool)
        -> some View
    {
        let isActive = tabManager.activeContainer?.id == container.id
        let isHovered = hoveredContainer == container.id
        let displayEmoji = isCompact && !isActive ? (isHovered ? container.emoji : ContainerConstants.defaultEmoji) :
            container.emoji
        let buttonSize = isCompact && !isActive ?
            (isHovered ? ContainerConstants.UI.compactButtonWidth + 4 : ContainerConstants.UI.compactButtonWidth) :
            ContainerConstants.UI.normalButtonWidth
        let fontSize: CGFloat = isCompact && !isActive ?
            (isHovered ? (container.emoji == ContainerConstants.defaultEmoji ? 24 : 12) : 12
            ) :
            (container.emoji == ContainerConstants.defaultEmoji ? 24 : 12)

        Button(action: {
            onContainerSelected(container)
        }) {
            HStack {
                Text(displayEmoji)
                    .font(.system(size: fontSize))
                    .foregroundColor(displayEmoji == ContainerConstants.defaultEmoji ? .primary : .secondary)
            }
            .frame(width: buttonSize, height: buttonSize)
            .grayscale(!isActive && !isHovered ? 0.5 : 0)
            .opacity(!isActive ? 0.5 : 1)
            .background(
                !isCompact && isHovered
                    ? theme.invertedSolidWindowBackgroundColor.opacity(0.1)
                    : isActive
                    ? theme.invertedSolidWindowBackgroundColor.opacity(0.15)
                    : .clear
            )
            .cornerRadius(8)
            .overlay(alignment: .topTrailing) {
                if agentTracker.isSpaceActive(container.id) {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .offset(x: 1, y: -1)
                }
            }
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: isActive || isHovered)
        .onHover { isHovering in
            withAnimation(.easeOut(duration: 0.15)) {
                hoveredContainer = isHovering ? container.id : nil
            }
        }
        .contextMenu {
            Button("Edit Container") {
                dialogManager.show { id in
                    EditContainerModal(
                        container: container,
                        dismiss: { dialogManager.dismiss(id: id) }
                    )
                    .environmentObject(tabManager)
                }
            }
            Button("Duplicate Space") {
                _ = tabManager.duplicateContainer(container)
            }
            Button("New Ephemeral Space") {
                _ = tabManager.createContainer(name: L10n.string("Ephemeral"), emoji: "🕶️", isEphemeral: true)
            }
            Divider()
            Button("Delete Container") {
                dialogManager.confirm(
                    title: L10n.format("Delete \"%@\"?", container.name),
                    message: L10n.string("All tabs in this space will be permanently removed."),
                    icon: .spaceCards,
                    confirmLabel: L10n.string("Delete"),
                    variant: .destructive
                ) {
                    tabManager.deleteContainer(container)
                }
            }
            .disabled(containers.count == 1) // disabled to avoid crashes
        }
    }
}
