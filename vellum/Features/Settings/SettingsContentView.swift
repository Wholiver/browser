import AppKit
import SwiftUI

enum SettingsTab: String, Hashable, CaseIterable {
    case general
    case spaces
    case extensions
    case passwords
    case shortcuts
    case searchEngines
    case agent

    var title: String {
        switch self {
        case .general: return L10n.string("General")
        case .spaces: return L10n.string("Spaces")
        case .extensions: return L10n.string("Extensions")
        case .passwords: return L10n.string("Passwords")
        case .shortcuts: return L10n.string("Shortcuts")
        case .searchEngines: return L10n.string("Search")
        case .agent: return L10n.string("Agent")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .spaces: return "rectangle.3.group"
        case .extensions: return "puzzlepiece.extension"
        case .passwords: return "key.horizontal"
        case .shortcuts: return "command"
        case .searchEngines: return "magnifyingglass"
        case .agent: return "sparkles"
        }
    }

    var subtitle: String {
        switch self {
        case .general:
            return L10n.string("Browser defaults, app behavior, and software updates.")
        case .spaces:
            return L10n.string("Space-specific defaults and per-space data controls.")
        case .extensions:
            return L10n.string("Built-in uBlock Origin Lite and local Chrome extensions.")
        case .passwords:
            return L10n.string("Password manager integration, vault access, and autofill behavior.")
        case .shortcuts:
            return L10n.string("Keyboard shortcuts and command mappings.")
        case .searchEngines:
            return L10n.string("Default search providers, AI engines, and custom shortcuts.")
        case .agent:
            return L10n.string("Let AI agents control Vellum with one-step setup and Space isolation.")
        }
    }
}

struct SettingsWindowRoot: View {
    @ObservedObject private var localizationManager = LocalizationManager.shared

    var body: some View {
        SettingsContentView()
            .environmentObject(ToastManager.shared)
            .environmentObject(localizationManager)
            .environment(\.locale, localizationManager.locale)
            .withTheme()
    }
}

struct SettingsContentView: View {
    static let selectedTabDefaultsKey = "settings.selectedTab"

    @Environment(\.theme) private var theme
    @AppStorage(Self.selectedTabDefaultsKey) private var selectionRawValue: String = SettingsTab.general.rawValue

    private var selection: Binding<SettingsTab> {
        Binding(
            get: { SettingsTab(rawValue: selectionRawValue) ?? .general },
            set: { selectionRawValue = $0.rawValue }
        )
    }

    private var selectedTab: SettingsTab {
        SettingsTab(rawValue: selectionRawValue) ?? .general
    }

    private var detailCornerRadius: CGFloat {
        if #available(macOS 26, *) {
            return 13
        } else {
            return 6
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarView
                .frame(width: 204)
                .frame(maxHeight: .infinity, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 0) {
                detailHeader
                detailView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(theme.background)
            .clipShape(RoundedRectangle(cornerRadius: detailCornerRadius, style: .continuous))
            .shadow(
                color: .black.opacity(theme.colorScheme == .dark ? 0.25 : 0.12),
                radius: detailCornerRadius,
                x: 0,
                y: 2
            )
            .padding(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 6))
        }
        .background(theme.subtleWindowBackgroundColor)
        .background(
            BlurEffectView(material: .underWindowBackground, blendingMode: .behindWindow)
        )
        .toast(manager: ToastManager.shared)
        .ignoresSafeArea(.container, edges: .top)
    }

    private var sidebarView: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                SettingsSidebarItem(
                    tab: tab,
                    isSelected: selectedTab == tab,
                    action: {
                        selection.wrappedValue = tab
                    }
                )
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 46)
        .padding(.bottom, 12)
    }

    private var detailHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(selectedTab.title)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(theme.foreground)

            Text(selectedTab.subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.mutedForeground)

            Rectangle()
                .fill(theme.foreground.opacity(0.08))
                .frame(height: 1)
                .padding(.top, 14)
        }
        .padding(.horizontal, 28)
        .padding(.top, 24)
        .padding(.bottom, 0)
    }

    @ViewBuilder
    private var detailView: some View {
        switch selectedTab {
        case .general:
            GeneralSettingsView()
        case .spaces:
            SpacesSettingsView()
        case .extensions:
            ExtensionsSettingsView()
        case .passwords:
            PasswordsSettingsView()
        case .shortcuts:
            ShortcutsSettingsView()
        case .searchEngines:
            SearchEngineSettingsView()
        case .agent:
            AgentSettingsView()
        }
    }
}

private struct SettingsSidebarItem: View {
    let tab: SettingsTab
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 16, height: 16)

                Text(tab.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)

                Spacer()
            }
            .foregroundStyle(
                isSelected
                    ? .white
                    : (isHovered ? theme.foreground : theme.mutedForeground)
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? theme.accent
                            : (isHovered ? theme.invertedSolidWindowBackgroundColor.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(ConditionallyConcentricRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
