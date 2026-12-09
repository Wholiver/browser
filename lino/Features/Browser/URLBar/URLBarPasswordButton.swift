import AppKit
import SwiftUI

/// Contextual URL bar key indicator that only appears when a newly submitted
/// credential is waiting to be saved or updated for the current tab.
struct URLBarPasswordButton: View {
    @ObservedObject var tab: Tab
    let foregroundColor: Color

    @ObservedObject private var settings = SettingsStore.shared

    @State private var isHovering = false
    @State private var isPopoverPresented = false

    private var shouldShowButton: Bool {
        settings.passwordsEnabled && !tab.isPrivate && tab.pendingPasswordSave != nil
    }

    private var cornerRadius: CGFloat {
        if #available(macOS 26, *) {
            return 10
        } else {
            return 6
        }
    }

    var body: some View {
        if shouldShowButton {
            Button {
                isPopoverPresented.toggle()
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color.accentColor)
                        .frame(width: 30, height: 30)
                        .background(
                            ConditionallyConcentricRectangle(cornerRadius: cornerRadius)
                                .fill(Color.accentColor.opacity(isHovering || isPopoverPresented ? 0.16 : 0.1))
                        )

                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .offset(x: -5, y: 5)
                }
            }
            .buttonStyle(PlainButtonStyle())
            .help(L10n.string("Save or update password for this site"))
            .onHover { isHovering = $0 }
            .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                if let pending = tab.pendingPasswordSave {
                    PendingPasswordSavePopover(
                        tab: tab,
                        pending: pending,
                        onClose: { isPopoverPresented = false }
                    )
                    .environment(\.locale, LocalizationManager.shared.locale)
                    .withTheme()
                }
            }
            .onChange(of: tab.isPasswordSavePopoverPresented) { _, presented in
                if presented, !isPopoverPresented {
                    isPopoverPresented = true
                } else if !presented, isPopoverPresented {
                    isPopoverPresented = false
                }
            }
            .onChange(of: isPopoverPresented) { _, presented in
                if tab.isPasswordSavePopoverPresented != presented {
                    tab.isPasswordSavePopoverPresented = presented
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
        }
    }
}

private struct PendingPasswordSavePopover: View {
    @ObservedObject var tab: Tab
    let pending: PendingPasswordSaveState
    let onClose: () -> Void

    @Environment(\.theme) private var theme

    @State private var draftUsername = ""
    @State private var draftPassword = ""
    @State private var revealDraftPassword = false
    @State private var saveErrorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SiteFaviconView(host: pending.normalizedHost, size: 22, cornerRadius: 6)

                VStack(alignment: .leading, spacing: 1) {
                    Text(pending.isUpdate ? L10n.string("Update Password?") : L10n.string("Save Password?"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.foreground)
                    Text(pending.normalizedHost)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()
            }

            if pending.isInsecurePage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 11))
                    Text(L10n.string("This page uses an insecure http:// connection."))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.mutedForeground)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                )
            }

            PopoverCredentialFormCard(
                username: $draftUsername,
                password: $draftPassword,
                isPasswordRevealed: $revealDraftPassword
            )

            if let saveErrorMessage {
                Text(saveErrorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.destructive)
            }

            HStack(spacing: 8) {
                PopoverActionPillButton(
                    title: L10n.string("Not Now"),
                    isPrimary: false,
                    isDisabled: false
                ) {
                    tab.passwordCoordinator?.dismissPendingSave()
                    onClose()
                }

                PopoverActionPillButton(
                    title: pending.isUpdate ? L10n.string("Update") : L10n.string("Save"),
                    isPrimary: true,
                    isDisabled: draftPassword.isEmpty
                ) {
                    commitSave()
                }
            }

            HStack {
                Spacer()
                Button(L10n.string("Never on This Site")) {
                    tab.passwordCoordinator?.suppressPromptsForPendingSite()
                    onClose()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(theme.mutedForeground)
                Spacer()
            }
        }
        .padding(12)
        .frame(width: 276)
        .onAppear {
            syncDraft()
        }
        .onChange(of: pending.id) { _, _ in
            syncDraft()
        }
    }

    private func syncDraft() {
        draftUsername = pending.username
        draftPassword = pending.password
        revealDraftPassword = false
        saveErrorMessage = nil
    }

    private func commitSave() {
        guard let coordinator = tab.passwordCoordinator else { return }
        switch coordinator.commitPendingSave(username: draftUsername, password: draftPassword) {
        case .success:
            saveErrorMessage = nil
            onClose()
        case let .failure(error):
            saveErrorMessage = error.localizedDescription
        }
    }
}
