import AppKit
import SwiftUI

struct SearchEngineStepView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared
    @StateObject private var searchEngineService = SearchEngineService()

    private var colors: OnboardingColors { OnboardingColors(colorScheme: colorScheme) }
    private let names = ["Google", "DuckDuckGo", "Bing", "Kagi", "Perplexity", "ChatGPT", "Claude", "Gemini"]

    private var selectedName: String {
        settings.globalDefaultSearchEngine ?? "Google"
    }

    var body: some View {
        let engines = names.compactMap { searchEngineService.getSearchEngine(byName: $0) }

        VStack(spacing: 16) {
            VStack(spacing: 5) {
                Text("Default search engine")
                    .font(.system(size: 24, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(colors.textPrimary)

                Text("Select your primary engine. Any engine can be invoked anytime by typing its alias and Tab")
                    .font(.system(size: 13))
                    .foregroundStyle(colors.textSecondary)
            }

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                spacing: 8
            ) {
                ForEach(engines, id: \.name) { engine in
                    engineButton(engine)
                }
            }
            .frame(maxWidth: 660)
        }
        .onAppear {
            searchEngineService.setTheme(theme)
        }
    }

    private func engineButton(_ engine: SearchEngine) -> some View {
        let isSelected = selectedName == engine.name

        return Button {
            performHapticFeedback(pattern: .alignment)
            withAnimation(OnboardingColors.ease) {
                settings.globalDefaultSearchEngine = engine.name == "Google" ? nil : engine.name
            }
        } label: {
            HStack(spacing: 8) {
                if !engine.icon.isEmpty, NSImage(named: engine.icon) != nil {
                    Image(engine.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                } else {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(engine.color)
                        .frame(width: 16, height: 16)
                        .overlay(
                            Text(String(engine.name.prefix(1)))
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white)
                        )
                }

                Text(engine.name)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 2)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(theme.accent)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? colors.surface : colors.surface.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(isSelected ? theme.accent : colors.hairline, lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(SubtlePressStyle())
    }
}
