import SwiftUI

// MARK: - Confirm Dialog

struct ConfirmDialogView: View {
    let title: String
    var message: String?
    var icon: LinoIconType?
    var iconColor: Color?
    var iconImage: Image?
    var confirmLabel: String = "Confirm"
    var confirmVariant: LinoButtonVariant = .default
    let onConfirm: () -> Void
    let onCancel: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        // Outer frame
        VStack(alignment: .leading, spacing: 0) {
            // Inner content
            VStack(alignment: .leading, spacing: 0) {
                if let iconImage {
                    Group {
                        iconImage
                            .resizable()
                            .scaledToFit()
                            .frame(width: 42, height: 42)
                    }
                    .padding(2)
                    .background(Color.white)
                    .cornerRadius(12)
                    .padding(.bottom, 16)
                } else if let icon {
                    LinoIcons(icon: icon, size: .custom(42), color: iconColor ?? theme.mutedForeground)
                        .padding(.bottom, 16)
                }

                Text(LocalizedStringKey(title))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(theme.foreground)

                if let message {
                    Text(LocalizedStringKey(message))
                        .font(.system(size: 13))
                        .foregroundColor(theme.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }

                Spacer()

                HStack {
                    LinoButton(label: "Cancel", variant: .secondary, keyboardShortcut: "esc", action: onCancel)
                    Spacer()
                    LinoButton(label: confirmLabel, variant: confirmVariant, keyboardShortcut: "return") {
                        onConfirm()
                        onCancel()
                    }
                }
            }
            .frame(width: ContainerConstants.UI.minDialogWidth, height: ContainerConstants.UI.minDialogHeight)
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
    }
}

// MARK: - View extension

extension View {
    func dialogs(manager: DialogManager) -> some View {
        self.overlay {
            DialogsOverlay(manager: manager)
        }
    }
}

private struct DialogsOverlay: View {
    @ObservedObject var manager: DialogManager
    @State private var dialogFrame: CGRect = .zero

    private static let transition: AnyTransition = .asymmetric(
        insertion: .offset(y: -16).combined(with: .scale(scale: 0.96)).combined(with: .opacity),
        removal: .offset(y: -16).combined(with: .scale(scale: 0.96)).combined(with: .opacity)
    )

    var body: some View {
        // EmptyView when no dialog — avoid a full-window empty ZStack stealing hits.
        if let dialog = manager.dialogs.last {
            ZStack {
                // AppKit scrim so PassThroughHostingView still treats the dimmer as
                // a real hit target (SwiftUI Color.black looks like a clear filler).
                OverlayScrimRepresentable(opacity: 0.4, excludedFrame: dialogFrame) {
                    manager.dismiss(id: dialog.id)
                }
                .ignoresSafeArea()
                .transition(.opacity)

                DialogContentView(content: dialog.content)
                    .id(dialog.id)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named("dialogsOverlaySpace"))
                    } action: { newFrame in
                        dialogFrame = newFrame
                    }
                    .transition(Self.transition)
            }
            .coordinateSpace(name: "dialogsOverlaySpace")
            .animation(.spring(response: 0.3, dampingFraction: 0.82), value: manager.dialogs.map(\.id))
        }
    }
}

private struct DialogContentView: View {
    let content: AnyView
    var body: some View {
        content
            .contentShape(Rectangle())
    }
}
