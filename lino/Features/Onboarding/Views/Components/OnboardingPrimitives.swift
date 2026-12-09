import AppKit
import SwiftUI

struct OnboardingColors {
    let colorScheme: ColorScheme
    var isDark: Bool { colorScheme == .dark }
    private var theme: Theme { Theme(colorScheme: colorScheme) }

    var canvas: Color { theme.background }
    var surface: Color { isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.92) }
    var surfaceHover: Color { isDark ? Color.white.opacity(0.12) : Color.white }
    var recessed: Color { isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.055) }
    var browserShell: Color {
        isDark ? Color(hex: "#1B1A19") : Color(hex: "#F1EAE0")
    }
    var textPrimary: Color { theme.foreground }
    var textSecondary: Color { theme.mutedForeground }
    var textMuted: Color { theme.mutedForeground.opacity(0.75) }
    var hairline: Color { isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.07) }
    var hairlineStrong: Color { isDark ? Color.white.opacity(0.15) : Color.black.opacity(0.12) }
    var positive: Color { isDark ? theme.success : Color(hex: "#2E8B57") }

    static let ease = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.2)
}

struct SubtlePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Refined native Lino primary CTA button — single crisp icon/keycap (never double-icon),
/// subtle hover sheen, tactile press scale, and concentric radius matching Lino's UI.
struct OnboardingPrimaryCTA: View {
    let label: String
    var showReturnKey: Bool = true
    var isLarge: Bool = false
    var haptic: NSHapticFeedbackManager.FeedbackPattern = .alignment
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    private var height: CGFloat { isLarge ? 42 : 34 }
    private var hPadding: CGFloat { isLarge ? 22 : 16 }
    private var radius: CGFloat { isLarge ? 11 : 9 }
    private var fontSize: CGFloat { isLarge ? 14 : 13 }

    var body: some View {
        Button {
            performHapticFeedback(pattern: haptic)
            action()
        } label: {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(label))
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(.white)

                if showReturnKey {
                    Image(systemName: "return")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 18, height: 18)
                        .background(Color.white.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .padding(.horizontal, hPadding)
            .frame(height: height)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: radius, style: .continuous)
                    .fill(theme.accent)
                    .brightness(isHovered ? 0.04 : 0)
            )
            .overlay(
                ConditionallyConcentricRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.white.opacity(0.16), lineWidth: 0.75)
            )
            .shadow(
                color: Color.black.opacity(isHovered ? 0.16 : 0.10),
                radius: isHovered ? 10 : 6,
                y: isHovered ? 4 : 2
            )
            .animation(.easeOut(duration: 0.14), value: isHovered)
        }
        .buttonStyle(SubtlePressStyle())
        .onHover { isHovered = $0 }
    }
}

/// Quiet ghost text button for Previous (muted by default, crisp on hover).
struct OnboardingGhostAction: View {
    let label: String
    var leadingIcon: String?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        Button {
            performHapticFeedback(pattern: .alignment)
            action()
        } label: {
            HStack(spacing: 5) {
                if let leadingIcon {
                    Image(systemName: leadingIcon)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(LocalizedStringKey(label))
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(isHovered ? colors.textPrimary : colors.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? colors.recessed : Color.clear)
            )
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtlePressStyle())
        .onHover { isHovered = $0 }
    }
}

/// Compact accessory that matches `OnboardingSegmentControl` chrome (same height, recessed track).
struct OnboardingCompactAccessory<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var content: () -> Content

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        content()
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(colors.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                    .fill(colors.recessed)
            )
            .overlay(
                ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(colors.hairline, lineWidth: 0.75)
            )
    }
}

/// Fluid matchedGeometryEffect segmented control with clean frosted track and crisp gliding thumb.
struct OnboardingSegmentControl<Item: Hashable & Identifiable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    var icon: ((Item) -> String?)?

    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var thumbNamespace

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSelected = selection == item
                Button {
                    guard selection != item else { return }
                    performHapticFeedback(pattern: .alignment)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        selection = item
                    }
                } label: {
                    HStack(spacing: 6) {
                        if let iconName = icon?(item) {
                            Image(systemName: iconName)
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        Text(LocalizedStringKey(title(item)))
                            .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? colors.textPrimary : colors.textSecondary)
                    .padding(.horizontal, 13)
                    .frame(height: 30)
                    .background {
                        if isSelected {
                            ConditionallyConcentricRectangle(cornerRadius: 7, style: .continuous)
                                .fill(colors.isDark ? Color.white.opacity(0.14) : Color.white)
                                .overlay(
                                    ConditionallyConcentricRectangle(cornerRadius: 7, style: .continuous)
                                        .stroke(colors.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.05), lineWidth: 0.75)
                                )
                                .shadow(
                                    color: colors.isDark ? .clear : Color.black.opacity(0.07),
                                    radius: 4,
                                    y: 1
                                )
                                .matchedGeometryEffect(id: "segmentThumb", in: thumbNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SubtlePressStyle())
            }
        }
        .padding(3)
        .background(
            ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                .fill(colors.recessed)
        )
        .overlay(
            ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                .stroke(colors.hairline, lineWidth: 0.75)
        )
    }
}

/// Continuous bottom half-window preview of the real Lino Browser interface.
/// Stays anchored at the bottom edge across all setup steps and updates live as the user
/// adjusts Language, Appearance, Sidebar Position, Search Engine, Import, AdBlock, and AI Agent.
struct LiveLinoHalfWindowPreview: View {
    @ObservedObject var viewModel: OnboardingViewModel
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    @AppStorage("ui.sidebar.position") private var sidebarPosition: SidebarPosition = .primary

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }
    private let searchEngineService = SearchEngineService()

    /// Lino's authentic Agent rainbow shimmer palette (matches `TabAgentRainbowShimmer.swift`).
    private var agentRainbowGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.98, green: 0.48, blue: 0.30),
                Color(red: 0.95, green: 0.32, blue: 0.52),
                Color(red: 0.82, green: 0.34, blue: 0.92),
                Color(red: 0.50, green: 0.38, blue: 0.98),
                Color(red: 0.28, green: 0.58, blue: 0.98),
                Color(red: 0.97, green: 0.68, blue: 0.24),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var showsURLBar: Bool {
        viewModel.currentStep == .privacyAndAgent
    }

    var body: some View {
        let sidebar = sidebarPane
        let webCard = browserCardPane

        HStack(spacing: 0) {
            if sidebarPosition == .primary {
                sidebar
                webCard
            } else {
                webCard
                sidebar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.browserShell)
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 14,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 14,
                style: .continuous
            )
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: 14,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 14,
                style: .continuous
            )
            .stroke(colors.hairlineStrong, lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(colors.isDark ? 0.35 : 0.10),
            radius: 24,
            y: 4
        )
        .animation(OnboardingColors.ease, value: sidebarPosition)
    }

    // MARK: - Window Traffic Lights (matches `WindowControls`)

    private var previewWindowControls: some View {
        HStack(spacing: 6) {
            Circle().fill(Color(hex: "#FF5F57")).frame(width: 9.5, height: 9.5)
            Circle().fill(Color(hex: "#FEBC2E")).frame(width: 9.5, height: 9.5)
            Circle().fill(Color(hex: "#28C840")).frame(width: 9.5, height: 9.5)
        }
    }

    // MARK: - Authentic Sidebar Pane (`SidebarView` + `SidebarHeader` + `ContainerView`)

    private var sidebarPane: some View {
        let spacesPreview = resolvedSidebarSpaces()
        let agentActive = viewModel.currentStep == .privacyAndAgent && settings.agentInterfaceEnabled

        return VStack(alignment: .leading, spacing: 0) {
            // Mirrors `SidebarView.swift:155-161` & `SidebarHeader.swift:19-97`
            if sidebarPosition == .primary {
                HStack(spacing: 0) {
                    previewWindowControls
                    Spacer()
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .frame(height: 36)
            } else {
                Spacer().frame(height: 8)
            }

            VStack(alignment: .leading, spacing: 11) {
                // Space indicator strip (shown prominently during Import step)
                if viewModel.currentStep == .importData, !viewModel.selectedSources.isEmpty {
                    HStack(spacing: 5) {
                        Text(spacesPreview.emoji)
                            .font(.system(size: 11))
                        Text(spacesPreview.activeTitle)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(theme.foreground)
                            .lineLimit(1)
                        Spacer()
                        if !spacesPreview.badge.isEmpty {
                            Text(spacesPreview.badge)
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(theme.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(theme.accent.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 4)
                }

                // Authentic 3-column `FavTabsGrid` (`FavTabItem.swift`: `theme.mutedBackground`, cornerRadius 10)
                HStack(spacing: 7) {
                    ForEach(Array(spacesPreview.favIcons.enumerated()), id: \.offset) { _, iconName in
                        ZStack {
                            ConditionallyConcentricRectangle(cornerRadius: 9, style: .continuous)
                                .fill(theme.mutedBackground)
                            Image(systemName: iconName)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.foreground.opacity(0.75))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                    }
                }

                // Authentic `PinnedTabsList` ("Pinned" + pinned row + Divider)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Pinned")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(theme.mutedForeground)
                        .padding(.leading, 4)

                    if let firstPinned = spacesPreview.pinnedRow {
                        previewTabRow(
                            icon: firstPinned.icon,
                            title: firstPinned.title,
                            isSelected: false,
                            showAgentShimmer: false
                        )
                    }
                }

                Divider()
                    .opacity(0.75)

                // Authentic `NormalTabsList`: `NewTabButton` first, then `TabItem` rows
                VStack(spacing: 4) {
                    HStack(spacing: 7) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .medium))
                            .frame(width: 14, height: 14)
                        Text("New Tab")
                            .font(.system(size: 11.5, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .frame(height: 26)

                    ForEach(Array(spacesPreview.normalRows.enumerated()), id: \.offset) { idx, row in
                        let isSelected = showsURLBar && idx == 0
                        previewTabRow(
                            icon: row.icon,
                            title: row.title,
                            isSelected: isSelected,
                            showAgentShimmer: isSelected && agentActive
                        )
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
        }
        .frame(width: 212)
    }

    /// Mirrors `TabItem.swift:153-224` (`theme.activeTabBackground` dark charcoal pill + white text in light mode).
    private func previewTabRow(
        icon: String,
        title: String,
        isSelected: Bool,
        showAgentShimmer: Bool
    ) -> some View {
        let fg: Color = isSelected ? .white : theme.foreground

        return HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(isSelected ? .white.opacity(0.9) : theme.foreground.opacity(0.65))
                .frame(width: 14, height: 14)

            Text(title)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(fg)
                .lineLimit(1)

            Spacer()
        }
        .padding(.horizontal, 7)
        .frame(height: 28)
        .background(
            isSelected ? theme.activeTabBackground : Color.clear,
            in: RoundedRectangle(cornerRadius: 8.5, style: .continuous)
        )
        .overlay {
            if showAgentShimmer {
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .stroke(agentRainbowGradient.opacity(0.82), lineWidth: 1.25)
            }
        }
    }

    private struct PreviewTabEntry {
        let icon: String
        let title: String
    }

    private struct SidebarPreviewData {
        let emoji: String
        let activeTitle: String
        let badge: String
        let favIcons: [String]
        let pinnedRow: PreviewTabEntry?
        let normalRows: [PreviewTabEntry]
    }

    private func resolvedSidebarSpaces() -> SidebarPreviewData {
        if viewModel.currentStep == .importData, !viewModel.selectedSources.isEmpty {
            let selected = ImportBrowserSource.allCases.filter { viewModel.selectedSources.contains($0) }
            let rows = selected.map { PreviewTabEntry(icon: "bookmark", title: "\($0.shortName) Data") }
            switch viewModel.destinationOption {
            case .separateSpaces:
                return SidebarPreviewData(
                    emoji: "🗂️",
                    activeTitle: selected.first?.defaultSpaceName ?? "Default",
                    badge: "\(selected.count) Spaces",
                    favIcons: ["globe", "star", "book"],
                    pinnedRow: rows.first,
                    normalRows: Array(rows.dropFirst())
                )
            case .mergedNewSpace:
                let name = viewModel.mergedSpaceName.trimmingCharacters(in: .whitespacesAndNewlines)
                return SidebarPreviewData(
                    emoji: "✨",
                    activeTitle: name.isEmpty ? L10n.string("Imported") : name,
                    badge: L10n.string("Combined"),
                    favIcons: ["globe", "star", "book"],
                    pinnedRow: rows.first,
                    normalRows: Array(rows.dropFirst())
                )
            case .existingSpace:
                let targetName = viewModel.existingContainers.first { $0.id == viewModel.selectedExistingContainerID }?.name ?? "Default"
                return SidebarPreviewData(
                    emoji: "📁",
                    activeTitle: targetName,
                    badge: L10n.string("Merge"),
                    favIcons: ["globe", "star", "book"],
                    pinnedRow: rows.first,
                    normalRows: Array(rows.dropFirst())
                )
            }
        }

        if viewModel.currentStep == .privacyAndAgent {
            return SidebarPreviewData(
                emoji: "🧭",
                activeTitle: "Default",
                badge: "",
                favIcons: ["globe", "chevron.left.forwardslash.chevron.right", "book"],
                pinnedRow: PreviewTabEntry(icon: "doc.text", title: "Swift Documentation"),
                normalRows: [
                    PreviewTabEntry(icon: "safari", title: "WebKit Release Notes"),
                    PreviewTabEntry(icon: "chevron.left.forwardslash.chevron.right", title: "GitHub · browser"),
                ]
            )
        }

        return SidebarPreviewData(
            emoji: "🧭",
            activeTitle: "Default",
            badge: "",
            favIcons: ["globe", "chevron.left.forwardslash.chevron.right", "book"],
            pinnedRow: PreviewTabEntry(icon: "doc.text", title: "Swift Documentation"),
            normalRows: [
                PreviewTabEntry(icon: "safari", title: "WebKit Release Notes"),
                PreviewTabEntry(icon: "chevron.left.forwardslash.chevron.right", title: "GitHub · browser"),
            ]
        )
    }

    // MARK: - Authentic Browser Content Card (`BrowserContentPaneViewController`)

    private var browserCardPane: some View {
        let agentActive = viewModel.currentStep == .privacyAndAgent && settings.agentInterfaceEnabled
        let cardRadius: CGFloat = 12

        return VStack(spacing: 0) {
            if showsURLBar {
                authenticURLBar
            }

            ZStack(alignment: .topLeading) {
                if viewModel.currentStep == .searchEngine {
                    searchLauncherInsideWindow
                } else if viewModel.currentStep == .privacyAndAgent {
                    privacyAgentInsideWindow
                } else {
                    homeViewInsideWindow
                }

                // When sidebar is on the right and HomeView is shown (no URLBar),
                // keep macOS traffic lights anchored at the top-left of the browser window.
                if !showsURLBar, sidebarPosition == .secondary {
                    previewWindowControls
                        .padding(.top, 11)
                        .padding(.leading, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme.background)
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: cardRadius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: cardRadius,
                style: .continuous
            )
        )
        .overlay(
            UnevenRoundedRectangle(
                topLeadingRadius: cardRadius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: cardRadius,
                style: .continuous
            )
            .stroke(
                agentActive ? AnyShapeStyle(agentRainbowGradient.opacity(0.75)) : AnyShapeStyle(colors.hairline),
                lineWidth: agentActive ? 1.75 : 0.75
            )
        )
        .shadow(
            color: Color.black.opacity(colors.isDark ? 0.30 : 0.06),
            radius: 10,
            y: 2
        )
        // Exact real card insets from `BrowserContentPaneViewController.swift:646-653`
        .padding(
            EdgeInsets(
                top: 6,
                leading: sidebarPosition == .secondary ? 6 : 0,
                bottom: 0,
                trailing: sidebarPosition == .primary ? 6 : 0
            )
        )
    }

    /// Mirrors `URLBar.swift:174-320`: left-aligned host + `/ title`, sidebar toggle on sidebar's edge,
    /// `< > ↻`, trailing `link` and `ellipsis` — NO centered pill, NO fake lock icon.
    private var authenticURLBar: some View {
        let btnFg = theme.foreground.opacity(0.5)

        return HStack(spacing: 4) {
            if sidebarPosition == .secondary {
                previewWindowControls
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
            }

            if sidebarPosition == .primary {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(btnFg)
                    .frame(width: 24, height: 24)
            }

            HStack(spacing: 2) {
                Image(systemName: "chevron.left")
                    .frame(width: 22, height: 24)
                Image(systemName: "chevron.right")
                    .opacity(0.45)
                    .frame(width: 22, height: 24)
                Image(systemName: "arrow.clockwise")
                    .frame(width: 22, height: 24)
            }
            .font(.system(size: 11.5, weight: .regular))
            .foregroundStyle(btnFg)

            HStack(spacing: 0) {
                Text("webkit.org")
                    .font(.system(size: 12.5))
                    .foregroundStyle(btnFg)
                Text(" / Release Notes")
                    .font(.system(size: 12.5))
                    .foregroundStyle(btnFg.opacity(0.6))
            }
            .lineLimit(1)
            .padding(.leading, 4)

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(btnFg)
                    .frame(width: 22, height: 22)

                Image(systemName: "ellipsis")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(btnFg)
                    .frame(width: 22, height: 22)

                if sidebarPosition == .secondary {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(btnFg)
                        .frame(width: 24, height: 24)
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 34)
        .background(theme.background)
    }

    /// Mirrors real `HomeView.swift` (`lino-logo-plain` + tagline + `LauncherView(clearOverlay: true)` input bar + `HomeShortcutsView`).
    private var homeViewInsideWindow: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 14)

            VStack(spacing: 8) {
                Image("lino-logo-plain")
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 40, height: 40)
                    .foregroundStyle(theme.foreground.opacity(0.2))

                Text("Where every click feels light.")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.foreground.opacity(0.2))
            }

            // Real `LauncherMain` search input bar embedded in `HomeView` (`LauncherView(clearOverlay: true)`)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(.placeholderTextColor))

                Text(L10n.string("Search the web or enter url..."))
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color(.placeholderTextColor))
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(width: 420, height: 42)
            .background(theme.launcherMainBackground)
            .clipShape(ConditionallyConcentricRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                ConditionallyConcentricRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(theme.foreground.opacity(colors.isDark ? 0.10 : 0.06), lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(colors.isDark ? 0.32 : 0.08),
                radius: 18,
                y: 9
            )
            .padding(.top, 16)

            HStack(spacing: 12) {
                homeShortcutPreviewTile(icon: "chevron.left.forwardslash.chevron.right", title: "GitHub")
                homeShortcutPreviewTile(icon: "safari", title: "WebKit")
                homeShortcutPreviewTile(icon: "doc.text", title: "Swift")
                homeShortcutPreviewTile(icon: "plus", title: L10n.string("Add Shortcut"), isAdd: true)
            }
            .padding(.top, 18)

            Spacer(minLength: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func homeShortcutPreviewTile(icon: String, title: String, isAdd: Bool = false) -> some View {
        VStack(spacing: 5) {
            ZStack {
                ConditionallyConcentricRectangle(cornerRadius: 11, style: .continuous)
                    .fill(theme.foreground.opacity(0.045))
                    .frame(width: 36, height: 36)

                Image(systemName: icon)
                    .font(.system(size: isAdd ? 12.5 : 13.5, weight: .medium))
                    .foregroundStyle(theme.foreground.opacity(isAdd ? 0.55 : 0.7))
            }

            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(theme.foreground.opacity(isAdd ? 0.6 : 0.7))
                .lineLimit(1)
        }
        .frame(width: 68)
    }

    /// Mirrors real `LauncherMain.swift` with active `SearchEngineCapsule` inside `HomeView` (`clearOverlay: true`).
    private var searchLauncherInsideWindow: some View {
        let engineName = settings.globalDefaultSearchEngine ?? "Google"
        let engine = searchEngineService.getSearchEngine(byName: engineName)
            ?? searchEngineService.getSearchEngine(.google)
        let engineColor = engine?.color ?? theme.accent
        let isAI = engine?.isAIChat ?? false
        let prompt = isAI
            ? L10n.format("Ask %@ anything", engineName)
            : L10n.format("Search on %@", engineName)
        let cardRadius: CGFloat = 18
        let rowRadius: CGFloat = 12

        return VStack(spacing: 0) {
            Spacer(minLength: 14)

            VStack(spacing: 7) {
                Image("lino-logo-plain")
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .foregroundStyle(theme.foreground.opacity(0.16))

                Text("Where every click feels light.")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(theme.foreground.opacity(0.16))
            }

            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    SearchEngineCapsule(
                        text: engineName,
                        color: engineColor,
                        foregroundColor: engine?.foregroundColor ?? .white,
                        icon: engine?.icon ?? ""
                    )
                    .layoutPriority(1)

                    Text(prompt)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color(.placeholderTextColor))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 8)

                    if let alias = engine?.aliases.first {
                        Text("\(alias) + Tab")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(colors.textMuted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(theme.foreground.opacity(0.05), in: Capsule(style: .continuous))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)

                Rectangle()
                    .fill(theme.foreground.opacity(0.055))
                    .frame(height: 1)
                    .padding(.horizontal, 10)

                VStack(spacing: 2) {
                    miniResultRow(
                        icon: isAI ? "sparkles" : "magnifyingglass",
                        title: isAI ? "Summarize current tab" : "WebKit release notes",
                        meta: engineName,
                        highlighted: true,
                        cornerRadius: rowRadius
                    )
                    miniResultRow(
                        icon: "clock",
                        title: "github.com/the-vellum/browser",
                        meta: "History",
                        highlighted: false,
                        cornerRadius: rowRadius
                    )
                }
                .padding(6)
            }
            .frame(width: 448)
            .background(theme.launcherMainBackground)
            .clipShape(ConditionallyConcentricRectangle(cornerRadius: cardRadius, style: .continuous))
            .overlay(
                ConditionallyConcentricRectangle(cornerRadius: cardRadius, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [
                                engineColor.opacity(colors.isDark ? 0.34 : 0.22),
                                engineColor.opacity(0.08)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: engineColor.opacity(colors.isDark ? 0.18 : 0.10), radius: 18, y: 8)
            .shadow(color: Color.black.opacity(colors.isDark ? 0.36 : 0.08), radius: 24, y: 14)
            .padding(.top, 14)

            Spacer(minLength: 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var privacyAgentInsideWindow: some View {
        VStack(alignment: .leading, spacing: 11) {
            if !settings.adBlocking {
                HStack {
                    Text("Sponsored banner · Third-party tracker")
                        .font(.system(size: 11.5))
                        .foregroundStyle(colors.textSecondary)
                    Spacer()
                    Text("Ad")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(colors.textMuted)
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(colors.recessed)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .transition(.opacity)
            }

            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(theme.foreground.opacity(0.14))
                    .frame(width: 210, height: 10)
                RoundedRectangle(cornerRadius: 3)
                    .fill(theme.foreground.opacity(0.08))
                    .frame(height: 7.5)
                RoundedRectangle(cornerRadius: 3)
                    .fill(theme.foreground.opacity(0.08))
                    .frame(width: 360, height: 7.5)
            }
            .padding(.top, 4)

            if settings.agentInterfaceEnabled {
                HStack(spacing: 8) {
                    Circle().fill(colors.positive).frame(width: 6.5, height: 6.5)
                    Text("lino-agent · \(settings.agentDefaultSpaceMode == .ask ? "Ask before acting" : "Follow active Space")")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(colors.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(colors.recessed.opacity(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(colors.hairline, lineWidth: 1)
                )
                .padding(.top, 4)
            }

            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .animation(OnboardingColors.ease, value: settings.adBlocking)
        .animation(OnboardingColors.ease, value: settings.agentInterfaceEnabled)
    }

    private func miniResultRow(
        icon: String,
        title: String,
        meta: String,
        highlighted: Bool = false,
        cornerRadius: CGFloat = 10
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(highlighted ? colors.textPrimary.opacity(0.88) : colors.textMuted)
                .frame(width: 16, alignment: .center)

            Text(title)
                .font(.system(size: 13, weight: highlighted ? .semibold : .medium))
                .foregroundStyle(highlighted ? colors.textPrimary : colors.textPrimary.opacity(0.82))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 8)

            Text(meta)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(colors.textMuted)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            highlighted
                ? theme.foreground.opacity(colors.isDark ? 0.10 : 0.06)
                : Color.clear,
            in: ConditionallyConcentricRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
    }
}
