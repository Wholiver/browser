import SwiftUI

/// Native Lino onboarding shell:
/// - Page 0 (`cover`): pure, uncluttered cover screen (logo, poetic tagline, centered Get Started button).
/// - Pages 1–6: classic two-band layout (upper controls + lower persistent live half-window of Lino).
struct OnboardingRootView: View {
    @ObservedObject var viewModel: OnboardingViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    @Namespace private var dotNamespace

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            topChrome
                .frame(height: 46)

            if viewModel.isCoverPage {
                CoverStepView(onStart: {
                    viewModel.goNext()
                })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity.combined(with: .scale(scale: 0.985)))
            } else {
                setupTwoBandView
                    .transition(.opacity)
            }
        }
        .frame(width: 920, height: 620)
        .background(theme.subtleWindowBackgroundColor)
        .background(
            BlurEffectView(material: .underWindowBackground, blendingMode: .behindWindow)
        )
        .toast(manager: ToastManager.shared)
    }

    private var setupTwoBandView: some View {
        VStack(spacing: 0) {
            // Upper band: step title + controls + navigation row
            VStack(spacing: 0) {
                stepControls
                    .id(viewModel.currentStep)
                    .transition(.opacity)
                    .frame(maxWidth: 780)
                    .frame(maxHeight: .infinity, alignment: .center)

                navigationRow
                    .frame(maxWidth: 780)
                    .padding(.bottom, 18)
            }
            .padding(.horizontal, 40)
            .frame(height: 290)

            // Lower band: persistent live half-window of Lino rising from the bottom edge
            LiveLinoHalfWindowPreview(viewModel: viewModel)
                .padding(.horizontal, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var topChrome: some View {
        ZStack {
            // Show refined progress dots only once inside setup steps (keep Cover pure)
            if !viewModel.isCoverPage {
                HStack(spacing: 6) {
                    ForEach(OnboardingStep.setupSteps) { step in
                        let isCurrent = step == viewModel.currentStep
                        let isVisited = step.rawValue <= viewModel.highestVisitedStepIndex

                        Button {
                            performHapticFeedback(pattern: .alignment)
                            viewModel.jumpTo(step: step)
                        } label: {
                            ZStack {
                                Capsule(style: .continuous)
                                    .fill(
                                        isVisited
                                            ? colors.textPrimary.opacity(0.24)
                                            : colors.textPrimary.opacity(0.11)
                                    )
                                    .frame(width: isCurrent ? 18 : 6, height: 6)

                                if isCurrent {
                                    Capsule(style: .continuous)
                                        .fill(theme.accent)
                                        .frame(width: 18, height: 6)
                                        .matchedGeometryEffect(id: "activeDot", in: dotNamespace)
                                }
                            }
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: viewModel.currentStep)
                        }
                        .buttonStyle(.plain)
                        .disabled(!isVisited || isCurrent)
                    }
                }
            }

        }
    }

    private var navigationRow: some View {
        HStack {
            if viewModel.canGoBack {
                OnboardingGhostAction(label: "Previous", leadingIcon: "chevron.left") {
                    viewModel.goBack()
                }
            }

            Spacer()

            OnboardingPrimaryCTA(
                label: viewModel.primaryButtonTitleKey,
                showReturnKey: !viewModel.isBootstrapping,
                isLarge: false,
                haptic: viewModel.isLastStep ? .generic : .alignment
            ) {
                viewModel.goNext()
            }
            .opacity(viewModel.isPrimaryActionDisabled ? 0.55 : 1)
            .allowsHitTesting(!viewModel.isPrimaryActionDisabled)
            .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder
    private var stepControls: some View {
        switch viewModel.currentStep {
        case .cover:
            EmptyView()
        case .language:
            WelcomeStepView()
        case .appearance:
            AppearanceLayoutStepView()
        case .searchEngine:
            SearchEngineStepView()
        case .importData:
            ImportDataStepView(viewModel: viewModel)
        case .privacyAndAgent:
            AgentSetupStepView()
        case .ready:
            ReadyStepView(viewModel: viewModel)
        }
    }
}
