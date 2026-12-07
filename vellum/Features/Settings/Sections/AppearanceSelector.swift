import SwiftUI

struct AppearanceSelector: View {
    @Binding var selection: AppAppearance
    @Environment(\.theme) private var theme

    private struct Option: Identifiable {
        let id = UUID()
        let appearance: AppAppearance
        let imageName: String
        let title: String
    }

    private var options: [Option] {
        [
            .init(appearance: .light, imageName: "appearance-light", title: L10n.string("Light")),
            .init(appearance: .dark, imageName: "appearance-dark", title: L10n.string("Dark")),
            .init(appearance: .system, imageName: "appearance-system", title: L10n.string("Auto"))
        ]
    }

    var body: some View {
        SettingsCard(header: "Appearance") {
            HStack(spacing: 16) {
                ForEach(options) { opt in
                    let isSelected = selection == opt.appearance

                    Button {
                        selection = opt.appearance
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(opt.imageName)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 116, height: 74)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(
                                            isSelected ? theme.accent : theme.foreground.opacity(0.12),
                                            lineWidth: isSelected ? 2 : 1
                                        )
                                )

                            Text(opt.title)
                                .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                                .foregroundStyle(isSelected ? theme.foreground : theme.mutedForeground)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
