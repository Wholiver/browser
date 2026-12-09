import SwiftUI

private enum SidebarSideChoice: String, CaseIterable, Identifiable {
    case left
    case right

    var id: String { rawValue }
    var position: SidebarPosition { self == .left ? .primary : .secondary }
    var titleKey: String { self == .left ? "Left Side Tabs" : "Right Side Tabs" }
    var icon: String { self == .left ? "sidebar.left" : "sidebar.right" }
}

struct AppearanceLayoutStepView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var appearanceManager: AppearanceManager
    @AppStorage("ui.sidebar.position") private var sidebarPosition: SidebarPosition = .primary

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }

    private var sideBinding: Binding<SidebarSideChoice> {
        Binding(
            get: { sidebarPosition == .primary ? .left : .right },
            set: { newValue in
                withAnimation(OnboardingColors.ease) {
                    sidebarPosition = newValue.position
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Appearance and sidebar")
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(colors.textPrimary)

                Text("Choose a theme and which side holds your vertical tabs")
                    .font(.system(size: 13.5))
                    .foregroundStyle(colors.textSecondary)
            }

            HStack(spacing: 14) {
                OnboardingSegmentControl(
                    items: AppAppearance.allCases,
                    selection: $appearanceManager.appearance,
                    title: { mode in
                        switch mode {
                        case .light: return "Light"
                        case .dark: return "Dark"
                        case .system: return "Auto"
                        }
                    },
                    icon: { mode in
                        switch mode {
                        case .light: return "sun.max"
                        case .dark: return "moon"
                        case .system: return "circle.lefthalf.filled"
                        }
                    }
                )

                OnboardingSegmentControl(
                    items: SidebarSideChoice.allCases,
                    selection: sideBinding,
                    title: { $0.titleKey },
                    icon: { $0.icon }
                )
            }
        }
        .multilineTextAlignment(.center)
    }
}
