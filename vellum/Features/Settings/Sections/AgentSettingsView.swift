import AppKit
import SwiftData
import SwiftUI

struct AgentSettingsView: View {
    @Environment(\.theme) private var theme
    @Query(sort: \TabContainer.lastAccessedAt, order: .reverse) private var containers: [TabContainer]
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var tracker = AgentActivityTracker.shared
    @EnvironmentObject private var toastManager: ToastManager

    @State private var copiedPrompt = false
    @State private var showAdvanced = false

    private var helperBinaryPath: String {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/vellum-agent")
            .path
        if FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        return "/Applications/Vellum.app/Contents/Helpers/vellum-agent"
    }

    private var setupPromptText: String {
        L10n.format("Run \"%@\" setup to install Vellum Browser control for yourself, then let me know when it's ready.", helperBinaryPath)
    }

    var body: some View {
        SettingsSection {
            SettingsCard(header: "Agent Control", showDivider: settings.agentInterfaceEnabled) {
                SettingsToggleRow(
                    title: "Allow AI Agents to control Vellum",
                    subtitle: "Lets local AI agents open pages, click, fill forms, and read content safely in Vellum.",
                    isOn: $settings.agentInterfaceEnabled
                )

                if settings.agentInterfaceEnabled {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(theme.success)
                            .frame(width: 7, height: 7)
                        Text("Ready for local AI agents")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.mutedForeground)
                    }
                    .padding(.top, 2)
                }
            }

            if settings.agentInterfaceEnabled {
                SettingsCard(
                    header: "Quick Setup",
                    description: "Send this short prompt to any AI agent (Claude Code, Codex, Cursor, Antigravity, OpenClaw, etc.) to install automatically."
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(setupPromptText)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(theme.foreground.opacity(0.9))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(theme.foreground.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(theme.foreground.opacity(0.08), lineWidth: 1)
                            )

                        HStack {
                            VellumButton(
                                label: copiedPrompt ? "Copied" : "Copy Setup Prompt",
                                variant: .default,
                                size: .sm,
                                leadingIcon: copiedPrompt ? "checkmark" : "doc.on.doc"
                            ) {
                                copyToPasteboard(setupPromptText, label: "Setup Prompt")
                                copiedPrompt = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                    copiedPrompt = false
                                }
                            }
                            Spacer()
                        }
                    }
                }

                SettingsCard(
                    header: "Default Space",
                    showDivider: !tracker.activeSessions.isEmpty
                ) {
                    SettingsRow(
                        title: "Agent Workspace",
                        subtitle: "Ask Every Time auto-connects when you only have one Space."
                    ) {
                        Picker("", selection: $settings.agentDefaultSpaceMode) {
                            Text("Ask Every Time (Recommended)").tag(AgentDefaultSpaceMode.ask)
                            Text("Follow Active Space").tag(AgentDefaultSpaceMode.active)
                            if !containers.isEmpty {
                                Divider()
                                ForEach(containers) { container in
                                    Text("\(container.emoji) \(container.name)")
                                        .tag(AgentDefaultSpaceMode.specific(container.id))
                                }
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                    }
                }

                if !tracker.activeSessions.isEmpty {
                    SettingsCard(header: "Active Sessions", showDivider: false) {
                        ForEach(tracker.activeSessions) { session in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(theme.success)
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(session.id) (\(session.clientName))")
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(theme.foreground)
                                    Text("\(session.spaceName ?? "Unbound") · \(session.activeURL ?? "No tab")")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(theme.mutedForeground)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                VellumButton(label: "Disconnect", variant: .secondary, size: .sm) {
                                    tracker.disconnectSession(session.id)
                                }
                            }
                        }
                    }
                }

                DisclosureGroup(isExpanded: $showAdvanced) {
                    SettingsRow(
                        title: "MCP Configuration (stdio)",
                        subtitle: "For clients that require a manual stdio MCP JSON entry."
                    ) {
                        VellumButton(label: "Copy JSON", variant: .secondary, size: .sm, leadingIcon: "doc.on.doc") {
                            copyToPasteboard(stdioMCPConfigJSON(), label: "MCP stdio config")
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Advanced")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.mutedForeground)
                }
                .padding(.top, 4)
            }
        }
    }

    private func copyToPasteboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        toastManager.show(L10n.format("Copied %@", label))
    }

    private func stdioMCPConfigJSON() -> String {
        """
        {
          "mcpServers": {
            "vellum": {
              "command": "~/.local/bin/vellum-agent",
              "args": ["mcp"]
            }
          }
        }
        """
    }
}
