import AppKit
import SwiftUI

struct URLBarMenuButton: View {
    @ObservedObject var tab: Tab
    let foregroundColor: Color
    let onShare: (NSView, NSRect) -> Void

    @State private var isMenuHovering = false
    @State private var isZoomHovering = false
    @State private var isPopoverPresented = false
    @State private var menuSourceView: NSView?

    private var zoomPercent: Int {
        Int((tab.pageZoom * 100.0).rounded())
    }

    private var isCustomZoom: Bool {
        zoomPercent != 100
    }

    private var cornerRadius: CGFloat {
        if #available(macOS 26, *) {
            return 10
        } else {
            return 6
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if isCustomZoom {
                Button {
                    isPopoverPresented.toggle()
                } label: {
                    Text("\(zoomPercent)%")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(isZoomHovering || isPopoverPresented ? foregroundColor : foregroundColor.opacity(0.85))
                        .padding(.horizontal, 7)
                        .frame(height: 26)
                        .background(
                            ConditionallyConcentricRectangle(cornerRadius: cornerRadius)
                                .fill(foregroundColor.opacity(isZoomHovering || isPopoverPresented ? 0.14 : 0.08))
                        )
                }
                .buttonStyle(PlainButtonStyle())
                .help(L10n.format("Page Zoom (%lld%%)", zoomPercent))
                .onHover { isZoomHovering = $0 }
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }

            Button {
                isPopoverPresented.toggle()
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(isMenuHovering || isPopoverPresented ? foregroundColor : foregroundColor.opacity(0.7))
                    .frame(width: 30, height: 30)
                    .background(
                        ConditionallyConcentricRectangle(cornerRadius: cornerRadius)
                            .fill(isMenuHovering || isPopoverPresented ? foregroundColor.opacity(0.1) : Color.clear)
                    )
            }
            .buttonStyle(PlainButtonStyle())
            .onHover { isMenuHovering = $0 }
            .background(
                MenuSourceView { nsView in
                    menuSourceView = nsView
                }
            )
            .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                URLBarPageMenuPopover(
                    tab: tab,
                    onShare: {
                        isPopoverPresented = false
                        guard let sourceView = menuSourceView else { return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            onShare(sourceView, sourceView.bounds)
                        }
                    },
                    onClose: {
                        isPopoverPresented = false
                    }
                )
                .environment(\.locale, LocalizationManager.shared.locale)
                .withTheme()
            }
        }
        .animation(.easeOut(duration: 0.15), value: isCustomZoom)
    }
}

// MARK: - Unified Page Menu Popover

private enum PageMenuDestination {
    case root
    case passwords
    case addPassword
}

private struct URLBarPageMenuPopover: View {
    @ObservedObject var tab: Tab
    let onShare: () -> Void
    let onClose: () -> Void

    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var passwordManager = PasswordManagerService.shared

    @State private var destination: PageMenuDestination = .root
    @State private var draftUsername = ""
    @State private var draftPassword = ""
    @State private var revealDraftPassword = false
    @State private var saveErrorMessage: String?
    @State private var statusMessage: String?
    @State private var copiedEntryID: String?

    private var hasValidWebOrigin: Bool {
        PasswordManagerService.normalizedOrigin(from: tab.url) != nil
    }

    private var canAccessSitePasswords: Bool {
        settings.passwordsEnabled && !tab.isPrivate && hasValidWebOrigin
    }

    private var matchingEntries: [SavedPasswordSummary] {
        guard canAccessSitePasswords else { return [] }
        return passwordManager.matchingEntries(for: tab.url, containerID: tab.container.id)
    }

    private var hostLabel: String {
        PasswordManagerService.normalizedHost(from: tab.url) ?? tab.url.absoluteString
    }

    var body: some View {
        Group {
            switch destination {
            case .root:
                rootMenuContent
            case .passwords:
                sitePasswordsContent
            case .addPassword:
                addPasswordContent
            }
        }
        .frame(width: destination == .addPassword ? 276 : 256)
        .padding(8)
        .animation(.easeOut(duration: 0.16), value: destination)
    }

    // MARK: - Root Menu

    private var rootMenuContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            zoomRow
                .padding(.horizontal, 6)
                .padding(.vertical, 4)

            subtleDivider

            if canAccessSitePasswords {
                PopoverMenuRow(
                    icon: "key",
                    title: L10n.string("Passwords"),
                    badge: matchingEntries.isEmpty ? nil : "\(matchingEntries.count)",
                    showsChevron: true
                ) {
                    statusMessage = nil
                    destination = .passwords
                }
            }

            PopoverMenuRow(
                icon: "square.and.arrow.up",
                title: L10n.string("Share link")
            ) {
                onShare()
            }

            subtleDivider

            PopoverMenuRow(
                icon: "arrow.up.left.and.arrow.down.right",
                title: L10n.string("Pinch zooms page"),
                isChecked: settings.pinchToZoomPageEnabled
            ) {
                settings.pinchToZoomPageEnabled.toggle()
            }
        }
    }

    // MARK: - Compact Segmented Zoom Control

    private var zoomRow: some View {
        let zoomPercent = Int((tab.pageZoom * 100.0).rounded())
        let isCustom = zoomPercent != 100

        return HStack(spacing: 8) {
            Text(L10n.string("Zoom"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.foreground)

            Spacer()

            HStack(spacing: 0) {
                ZoomSegmentButton(
                    isDisabled: tab.pageZoom <= BrowserPage.minimumPageZoom + 0.005,
                    help: L10n.string("Zoom Out")
                ) {
                    tab.zoomOut()
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 11, weight: .semibold))
                }
                .frame(width: 28, height: 26)

                Rectangle()
                    .fill(theme.foreground.opacity(0.08))
                    .frame(width: 1, height: 14)

                ZoomSegmentButton(
                    isDisabled: !isCustom,
                    help: L10n.string("Reset to 100%")
                ) {
                    tab.resetPageZoom()
                } label: {
                    Text("\(zoomPercent)%")
                        .font(.system(size: 11.5, weight: isCustom ? .semibold : .medium))
                        .monospacedDigit()
                        .foregroundStyle(isCustom ? Color.accentColor : theme.foreground.opacity(0.85))
                }
                .frame(width: 48, height: 26)

                Rectangle()
                    .fill(theme.foreground.opacity(0.08))
                    .frame(width: 1, height: 14)

                ZoomSegmentButton(
                    isDisabled: tab.pageZoom >= BrowserPage.maximumPageZoom - 0.005,
                    help: L10n.string("Zoom In")
                ) {
                    tab.zoomIn()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                }
                .frame(width: 28, height: 26)
            }
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.foreground.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(theme.foreground.opacity(0.07), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    // MARK: - Site Passwords Subview

    private var sitePasswordsContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                PopoverIconButton(systemName: "chevron.left", help: L10n.string("Back")) {
                    destination = .root
                }

                SiteFaviconView(host: hostLabel, size: 16, cornerRadius: 4)

                Text(hostLabel)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)

            subtleDivider

            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }

            if !matchingEntries.isEmpty {
                VStack(spacing: 2) {
                    ForEach(matchingEntries.prefix(5)) { entry in
                        SavedCredentialMenuRow(
                            entry: entry,
                            isCopied: copiedEntryID == entry.id,
                            onCopyUsername: {
                                passwordManager.copyToPasteboard(entry.username)
                                statusMessage = L10n.string("Username copied")
                            },
                            onCopyPassword: {
                                copyProtectedPassword(entry)
                            }
                        )
                    }
                }
                .padding(.vertical, 2)

                subtleDivider
            }

            PopoverMenuRow(
                icon: "plus",
                title: L10n.string("Save Password for This Site...")
            ) {
                draftUsername = ""
                draftPassword = ""
                revealDraftPassword = false
                saveErrorMessage = nil
                destination = .addPassword
            }

            PopoverMenuRow(
                icon: "key.viewfinder",
                title: L10n.string("Manage All Passwords...")
            ) {
                onClose()
                openPasswordsWindow()
            }
        }
    }

    // MARK: - Inline Manual Add Subview

    private var addPasswordContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                PopoverIconButton(systemName: "chevron.left", help: L10n.string("Back")) {
                    destination = .passwords
                }

                SiteFaviconView(host: hostLabel, size: 18, cornerRadius: 5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )

                Text(hostLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()
            }

            PopoverCredentialFormCard(
                username: $draftUsername,
                password: $draftPassword,
                isPasswordRevealed: $revealDraftPassword,
                onGeneratePassword: {
                    draftPassword = passwordManager.generateStrongPassword()
                    revealDraftPassword = true
                }
            )

            if let saveErrorMessage {
                Text(saveErrorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.destructive)
                    .padding(.horizontal, 2)
            }

            HStack(spacing: 8) {
                PopoverActionPillButton(
                    title: L10n.string("Cancel"),
                    isPrimary: false,
                    isDisabled: false
                ) {
                    destination = .passwords
                }

                PopoverActionPillButton(
                    title: L10n.string("Save"),
                    isPrimary: true,
                    isDisabled: draftPassword.isEmpty
                ) {
                    saveManualCredential()
                }
            }
        }
        .padding(4)
    }

    private var subtleDivider: some View {
        Divider()
            .opacity(0.45)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
    }

    // MARK: - Actions

    private func saveManualCredential() {
        do {
            try passwordManager.upsertCredential(
                for: tab.url,
                username: draftUsername,
                password: draftPassword,
                containerID: tab.container.id
            )
            saveErrorMessage = nil
            statusMessage = L10n.string("Password saved")
            destination = .passwords
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }

    private func copyProtectedPassword(_ entry: SavedPasswordSummary) {
        Task {
            let authenticated = await passwordManager.authenticate(
                reason: L10n.format("Copy the saved password for %@ on %@", entry.displayUsername, entry.host)
            )
            guard authenticated else { return }
            await MainActor.run {
                if let password = try? passwordManager.revealPassword(for: entry) {
                    passwordManager.copySensitiveToPasteboard(password)
                    copiedEntryID = entry.id
                    statusMessage = L10n.string("Password copied (clears in 90s)")
                }
            }
        }
    }
}

// MARK: - Reusable Polished Popover Controls

struct PopoverCredentialFormCard: View {
    @Binding var username: String
    @Binding var password: String
    @Binding var isPasswordRevealed: Bool
    var onGeneratePassword: (() -> Void)?

    @Environment(\.theme) private var theme
    @State private var isEyeHovering = false
    @State private var isGenHovering = false

    private var cardFill: Color {
        theme.colorScheme == .dark
            ? Color(nsColor: .controlBackgroundColor).opacity(0.72)
            : Color(nsColor: .textBackgroundColor).opacity(0.78)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "person")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(theme.mutedForeground)
                    .frame(width: 16, alignment: .center)

                TextField(LocalizedStringKey("Username or email"), text: $username)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.foreground)
            }
            .padding(.horizontal, 11)
            .frame(height: 36)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
                .padding(.leading, 35)

            HStack(spacing: 8) {
                Image(systemName: "key")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(theme.mutedForeground)
                    .frame(width: 16, alignment: .center)

                Group {
                    if isPasswordRevealed {
                        TextField(LocalizedStringKey("Password"), text: $password)
                    } else {
                        SecureField(LocalizedStringKey("Password"), text: $password)
                    }
                }
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.foreground)

                HStack(spacing: 2) {
                    Button {
                        isPasswordRevealed.toggle()
                    } label: {
                        Image(systemName: isPasswordRevealed ? "eye.slash" : "eye")
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(theme.mutedForeground.opacity(isEyeHovering ? 1 : 0.8))
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(isEyeHovering ? 0.07 : 0))
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { isEyeHovering = $0 }
                    .help(isPasswordRevealed ? L10n.string("Hide password") : L10n.string("Reveal password"))

                    if let onGeneratePassword {
                        Button(action: onGeneratePassword) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundStyle(theme.mutedForeground.opacity(isGenHovering ? 1 : 0.8))
                                .frame(width: 22, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.primary.opacity(isGenHovering ? 0.07 : 0))
                                )
                        }
                        .buttonStyle(.plain)
                        .onHover { isGenHovering = $0 }
                        .help(L10n.string("Generate strong password"))
                    }
                }
            }
            .padding(.leading, 11)
            .padding(.trailing, 7)
            .frame(height: 36)
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.09), lineWidth: 0.5)
        )
    }
}

struct PopoverActionPillButton: View {
    let title: String
    let isPrimary: Bool
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    private var backgroundFill: Color {
        if isPrimary {
            if isDisabled {
                return Color.accentColor.opacity(0.36)
            }
            return isHovering ? Color.accentColor.opacity(0.88) : Color.accentColor
        } else {
            return Color.primary.opacity(isHovering ? 0.11 : 0.07)
        }
    }

    private var labelColor: Color {
        if isPrimary {
            return isDisabled ? Color.white.opacity(0.88) : Color.white
        }
        return theme.foreground.opacity(0.85)
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: isPrimary ? .semibold : .medium))
                .foregroundStyle(labelColor)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(backgroundFill)
                )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovering = $0 }
    }
}

private struct PopoverMenuRow: View {
    let icon: String
    let title: String
    var badge: String?
    var showsChevron: Bool = false
    var isChecked: Bool = false
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(theme.foreground.opacity(0.75))
                    .frame(width: 16, alignment: .center)

                Text(title)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(theme.foreground)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if let badge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(theme.mutedForeground)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(theme.foreground.opacity(0.08))
                        )
                }

                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                } else if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.mutedForeground.opacity(0.7))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.foreground.opacity(isHovering ? 0.08 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct SavedCredentialMenuRow: View {
    let entry: SavedPasswordSummary
    let isCopied: Bool
    let onCopyUsername: () -> Void
    let onCopyPassword: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(entry.displayUsername)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(entry.username.isEmpty ? theme.mutedForeground : theme.foreground)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            PopoverIconButton(systemName: "person", help: L10n.string("Copy username"), action: onCopyUsername)
                .opacity(isHovering ? 1 : 0.65)

            PopoverIconButton(
                systemName: isCopied ? "checkmark" : "key.fill",
                tint: isCopied ? .green : nil,
                help: L10n.string("Copy password"),
                action: onCopyPassword
            )
            .opacity(isHovering || isCopied ? 1 : 0.75)
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(theme.foreground.opacity(isHovering ? 0.07 : 0))
        )
        .onHover { isHovering = $0 }
    }
}

private struct ZoomSegmentButton<Label: View>: View {
    let isDisabled: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(theme.foreground.opacity(isDisabled ? 0.3 : 0.85))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(isHovering && !isDisabled ? theme.foreground.opacity(0.08) : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(help)
        .onHover { isHovering = $0 }
    }
}

private struct PopoverIconButton: View {
    let systemName: String
    var tint: Color?
    let help: String
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint ?? theme.foreground.opacity(isHovering ? 0.95 : 0.65))
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.foreground.opacity(isHovering ? 0.08 : 0))
                )
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { isHovering = $0 }
    }
}

private struct MenuSourceView: NSViewRepresentable {
    let onViewCreated: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        DispatchQueue.main.async {
            onViewCreated(view)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
