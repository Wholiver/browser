import SwiftUI

struct SettingsCard<Content: View>: View {
    var header: String?
    var description: String?
    var showDivider: Bool = true
    @ViewBuilder var content: () -> Content

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if header != nil || description != nil {
                VStack(alignment: .leading, spacing: 3) {
                    if let header {
                        Text(LocalizedStringKey(header))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.foreground)
                    }
                    if let description {
                        Text(LocalizedStringKey(description))
                            .font(.system(size: 12))
                            .foregroundStyle(theme.mutedForeground)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                content()
            }

            if showDivider {
                Rectangle()
                    .fill(theme.foreground.opacity(0.08))
                    .frame(height: 1)
                    .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    var subtitle: String?
    var isLocalized: Bool = true
    @ViewBuilder var control: () -> Control

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                if isLocalized {
                    Text(LocalizedStringKey(title))
                        .font(.system(size: 13))
                        .foregroundStyle(theme.foreground)
                } else {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(theme.foreground)
                }

                if let subtitle {
                    if isLocalized {
                        Text(LocalizedStringKey(subtitle))
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedForeground)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedForeground)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Spacer(minLength: 16)

            control()
        }
        .frame(minHeight: 24)
    }
}

struct SettingsToggleRow: View {
    let title: String
    var subtitle: String?
    var isLocalized: Bool = true
    @Binding var isOn: Bool
    var isDisabled: Bool = false

    @Environment(\.theme) private var theme

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, isLocalized: isLocalized) {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(theme.accent)
                .disabled(isDisabled)
        }
    }
}

struct SettingsInlineIconButton: View {
    let systemName: String
    var helpText: String = ""
    var tint: Color?
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(
                    tint ?? (isHovered ? theme.foreground : theme.mutedForeground)
                )
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? theme.mutedBackground.opacity(0.75) : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .opacity(isDisabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(LocalizedStringKey(helpText))
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: 0.12), value: isHovered)
    }
}
