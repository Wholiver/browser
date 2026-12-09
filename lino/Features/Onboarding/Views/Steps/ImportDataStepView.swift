import SwiftUI

struct ImportDataStepView: View {
    @ObservedObject var viewModel: OnboardingViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        Group {
            if viewModel.isBootstrapping {
                bootstrapProgressPanel
            } else {
                selectionPanel
            }
        }
        .onAppear {
            viewModel.prepareImportStepIfNeeded()
        }
    }

    private var selectionPanel: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("Import your browser data")
                    .font(.system(size: 22, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(colors.textPrimary)

                Text("Bring bookmarks, history, and Spaces from other browsers into Lino")
                    .font(.system(size: 13))
                    .foregroundStyle(colors.textSecondary)
            }

            HStack(spacing: 8) {
                ForEach(ImportBrowserSource.allCases) { source in
                    browserChip(for: source)
                }
            }

            HStack(spacing: 8) {
                OnboardingSegmentControl(
                    items: ImportDestinationOption.allCases,
                    selection: $viewModel.destinationOption,
                    title: { $0.titleKey }
                )

                if viewModel.destinationOption == .existingSpace, !viewModel.existingContainers.isEmpty {
                    existingSpaceMenu
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
            }
            .animation(OnboardingColors.ease, value: viewModel.destinationOption)

            if viewModel.isDetectingBrowsers {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.string("Scanning browsers..."))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(colors.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let error = viewModel.importErrorMessage {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.destructive)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var bootstrapProgressPanel: some View {
        VStack(spacing: 16) {
            Text(
                viewModel.bootstrapPhase == .initializing
                    ? L10n.string("Initializing Lino")
                    : L10n.string("Importing your data")
            )
            .font(.system(size: 22, weight: .semibold))
            .tracking(-0.4)
            .foregroundStyle(colors.textPrimary)

            VStack(alignment: .leading, spacing: 8) {
                Text(viewModel.bootstrapPhase == .initializing
                    ? L10n.string("Initialization")
                    : L10n.string("Import"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.textPrimary)

                ProgressView(value: viewModel.bootstrapProgress)
                    .progressViewStyle(.linear)
                    .tint(theme.accent)
                    .animation(.easeOut(duration: 0.16), value: viewModel.bootstrapProgress)
            }
            .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity)
    }

    private func browserChip(for source: ImportBrowserSource) -> some View {
        let status = viewModel.detectionStatuses[source] ?? .notInstalled
        let isSelected = viewModel.selectedSources.contains(source)
        let isEnabled = status.isImportable
        let needsSafariAuth: Bool = {
            if source == .safari, case .needsPermission = status, viewModel.safariCustomFileURL == nil {
                return true
            }
            return false
        }()

        return Button {
            performHapticFeedback(pattern: .alignment)
            viewModel.toggleSource(source)
        } label: {
            HStack(spacing: 8) {
                BrowserSourceIcon(
                    source: source,
                    size: 16,
                    fallbackForeground: isEnabled ? colors.textPrimary : colors.textMuted
                )
                .opacity(isEnabled || needsSafariAuth ? 1.0 : 0.55)

                VStack(alignment: .leading, spacing: 1) {
                    Text(source.shortName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isEnabled || needsSafariAuth ? colors.textPrimary : colors.textMuted)
                    Text(chipStatus(status))
                        .font(.system(size: 10.5))
                        .foregroundStyle(needsSafariAuth ? theme.accent : colors.textMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !needsSafariAuth {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(isSelected ? theme.accent : colors.hairlineStrong)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? colors.surface : colors.surface.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(isSelected ? theme.accent : colors.hairline, lineWidth: isSelected ? 1.5 : 1)
            )
            .opacity(isEnabled || needsSafariAuth ? 1.0 : 0.52)
        }
        .buttonStyle(SubtlePressStyle())
        .disabled(!isEnabled && !needsSafariAuth)
    }

    private var existingSpaceMenu: some View {
        let selectedName = viewModel.existingContainers
            .first(where: { $0.id == viewModel.selectedExistingContainerID })?
            .name ?? L10n.string("Space")

        return Menu {
            ForEach(viewModel.existingContainers) { container in
                Button(container.name) {
                    viewModel.selectedExistingContainerID = container.id
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(selectedName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(colors.textMuted)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                    .fill(colors.isDark ? Color.white.opacity(0.14) : Color.white)
            )
            .overlay(
                ConditionallyConcentricRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(colors.hairline, lineWidth: 0.75)
            )
            .shadow(
                color: colors.isDark ? .clear : Color.black.opacity(0.07),
                radius: 4,
                y: 1
            )
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
    }

    private func chipStatus(_ status: BrowserDetectionStatus) -> String {
        switch status {
        case .available(let bookmarks, let history, _):
            if bookmarks > 0, history > 0 {
                return L10n.format("%lld bookmarks · %lld history", bookmarks, history)
            }
            if history > 0 {
                return L10n.format("%lld history found", history)
            }
            return L10n.format("%lld bookmarks found", bookmarks)
        case .needsPermission:
            return L10n.string("Authorize")
        case .notInstalled:
            return L10n.string("Not detected")
        case .empty:
            return L10n.string("No data found")
        }
    }
}
