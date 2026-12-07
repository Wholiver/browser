import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ExtensionsSettingsView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var toastManager: ToastManager
    @ObservedObject private var extensionManager = ExtensionManagerService.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if extensionManager.requiresRestartToApply {
                    restartBanner
                }

                SettingsCard(header: "Built-in Ad Blocker") {
                    if let ubol = extensionManager.builtInUBOL {
                        extensionRow(ubol)
                    } else {
                        SettingsRow(
                            title: "uBlock Origin Lite",
                            subtitle: "Bundled extension not found. Run ./scripts/fetch-cef.sh and rebuild."
                        ) {
                            EmptyView()
                        }
                    }
                }

                SettingsCard(header: "Local Chrome Extensions") {
                    SettingsRow(
                        title: "Install Extension",
                        subtitle: "Load an unpacked Chrome extension folder or import a local .crx package."
                    ) {
                        HStack(spacing: 8) {
                            VellumButton(label: "Load Unpacked", variant: .outline, size: .sm) {
                                pickUnpackedExtension()
                            }
                            VellumButton(label: "Import CRX", variant: .outline, size: .sm) {
                                pickCRXExtension()
                            }
                        }
                    }

                    if extensionManager.userExtensions.isEmpty {
                        Text("No local Chrome extensions installed yet.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.mutedForeground)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(extensionManager.userExtensions) { ext in
                            extensionRow(ext)
                        }
                    }
                }
            }
            .padding(28)
        }
    }

    private var restartBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(theme.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text("Restart required to apply extension changes")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.foreground)
                Text("Chromium loads enabled extensions when Vellum starts.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedForeground)
            }

            Spacer()

            VellumButton(label: "Relaunch Vellum", variant: .secondary, size: .sm) {
                extensionManager.relaunchApplication()
            }
        }
        .padding(14)
        .background(theme.accent.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(theme.accent.opacity(0.25), lineWidth: 1)
        )
    }

    private func extensionRow(_ ext: BrowserExtension) -> some View {
        SettingsRow(
            title: "\(ext.name) \(ext.version)",
            subtitle: ext.summary.isEmpty ? "Manifest V\(ext.manifestVersion)" : "\(ext.summary) · MV\(ext.manifestVersion)"
        ) {
            HStack(spacing: 10) {
                if !ext.isBuiltIn {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ext.path)])
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.mutedForeground)
                    }
                    .buttonStyle(.plain)
                    .help("Show in Finder")

                    Button(role: .destructive) {
                        extensionManager.removeExtension(id: ext.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.mutedForeground)
                    }
                    .buttonStyle(.plain)
                    .help("Remove Extension")
                }

                Toggle(
                    "",
                    isOn: Binding(
                        get: { ext.isEnabled },
                        set: { extensionManager.setEnabled($0, for: ext.id) }
                    )
                )
                .toggleStyle(.switch)
                .labelsHidden()
            }
        }
    }

    private func pickUnpackedExtension() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = L10n.string("Select an unpacked Chrome extension folder containing manifest.json.")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let installed = try extensionManager.installUnpackedExtension(from: url)
                toastManager.show(L10n.format("Installed %@", installed.name), icon: .system("puzzlepiece.extension"))
            } catch {
                toastManager.show(error.localizedDescription, type: .error)
            }
        }
    }

    private func pickCRXExtension() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let crxType = UTType(filenameExtension: "crx") {
            panel.allowedContentTypes = [crxType]
        }
        panel.message = L10n.string("Select a local Chrome extension (.crx) package.")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let installed = try extensionManager.installCRXExtension(from: url)
                toastManager.show(L10n.format("Installed %@", installed.name), icon: .system("puzzlepiece.extension"))
            } catch {
                toastManager.show(error.localizedDescription, type: .error)
            }
        }
    }
}
