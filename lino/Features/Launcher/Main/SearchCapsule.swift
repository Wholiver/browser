import SwiftUI

struct SearchEngineCapsule: View {
    let text: String
    let color: Color
    let foregroundColor: Color
    let icon: String

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            capsuleIcon
                .frame(width: 13, height: 13)
                .foregroundStyle(foregroundColor.opacity(0.95))

            Text(text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(foregroundColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 5)
        .fixedSize()
        .background(color, in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
        )
        .shadow(color: color.opacity(0.28), radius: 6, y: 2)
        .accessibilityLabel(text)
    }

    @ViewBuilder
    private var capsuleIcon: some View {
        if icon.isEmpty {
            Image(systemName: "magnifyingglass")
                .resizable()
                .scaledToFit()
        } else {
            Image(icon)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
        }
    }
}
