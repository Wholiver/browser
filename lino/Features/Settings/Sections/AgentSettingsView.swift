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

    private var helperBinaryPath: String {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/lino-agent")
            .path
        if FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        return "/Applications/Lino.app/Contents/Helpers/lino-agent"
    }

    private var setupPromptText: String {
        L10n.format(
            "Run \"%@\" setup to install Lino Browser control for yourself, then let me know when it's ready.",
            helperBinaryPath
        )
    }

    var body: some View {
        SettingsCard(header: "AI Agent") {
            SettingsToggleRow(
                title: "Allow AI Agents to control Lino",
                subtitle: "Lets local AI agents interact with pages in an isolated Space.",
                isOn: $settings.agentInterfaceEnabled
            )

            if settings.agentInterfaceEnabled {
                SettingsRow(
                    title: "Agent Workspace",
                    subtitle: "Choose which Space AI agents connect to by default."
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

                SettingsToggleRow(
                    title: "Show edge glow",
                    subtitle: "Show a subtle glow around pages while an AI agent is active.",
                    isOn: $settings.agentEdgeGlowEnabled
                )

                SettingsRow(
                    title: "Connect AI Assistant",
                    subtitle: "Copy one message and send it to your AI assistant (such as Claude or Cursor) to connect automatically."
                ) {
                    LinoButton(
                        label: copiedPrompt ? "Copied" : "Copy Setup Message",
                        variant: .secondary,
                        size: .sm,
                        leadingIcon: copiedPrompt ? "checkmark" : nil
                    ) {
                        copyToPasteboard(setupPromptText, label: L10n.string("Setup Message"))
                        copiedPrompt = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            copiedPrompt = false
                        }
                    }
                }

                if !tracker.activeSessions.isEmpty {
                    ForEach(tracker.activeSessions) { session in
                        SettingsRow(
                            title: "\(session.clientName) · \(session.spaceName ?? L10n.string("Unbound"))",
                            subtitle: session.activeURL ?? L10n.string("Connected"),
                            isLocalized: false
                        ) {
                            LinoButton(label: "Disconnect", variant: .secondary, size: .sm) {
                                tracker.disconnectSession(session.id)
                            }
                        }
                    }
                }
            }
        }
    }

    private func copyToPasteboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        toastManager.show(L10n.format("Copied %@", label))
    }
}
