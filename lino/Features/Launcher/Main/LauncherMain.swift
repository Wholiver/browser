import SwiftUI

struct LauncherMain: View {
    @Binding var text: String
    @Binding var match: LauncherMatch?
    var isFocused: FocusState<Bool>.Binding
    let onTabPress: () -> Void
    let onSubmit: (String?) -> Void
    @ObservedObject var viewModel: LauncherViewModel

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                if match == nil {
                    Image(systemName: getIconName(match: match, text: text))
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .foregroundStyle(Color(.placeholderTextColor))
                }

                if match != nil {
                    SearchEngineCapsule(
                        text: match?.text ?? "",
                        color: match?.color ?? .blue,
                        foregroundColor: match?.foregroundColor ?? .white,
                        icon: match?.icon ?? ""
                    )
                    .layoutPriority(1)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
                LauncherTextField(
                    text: $text,
                    font: NSFont.systemFont(ofSize: 16, weight: .medium),
                    onTab: onTabPress,
                    onSubmit: {
                        if match != nil {
                            onSubmit(text)
                        } else {
                            viewModel.executeCommand()
                        }
                    },
                    onDelete: {
                        if text.isEmpty, let currentMatch = match {
                            text = currentMatch.originalAlias
                            match = nil
                            return true
                        }
                        return false
                    },
                    onMoveUp: {
                        viewModel.moveFocusedElement(.up)
                    },
                    onMoveDown: {
                        viewModel.moveFocusedElement(.down)
                    },
                    cursorColor: match?.color ?? theme.foreground,
                    placeholder: getPlaceholder(match: match)
                )
                .onChange(of: text) { _, newValue in
                    viewModel.currentText = newValue
                    viewModel.searchHandler(newValue)
                }
                .textFieldStyle(PlainTextFieldStyle())
                .focused(isFocused)
            }
            .animation(.easeOut(duration: 0.14), value: match?.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)

            if match == nil, !viewModel.suggestions.isEmpty {
                LauncherSuggestionsView(
                    text: $text,
                    suggestions: $viewModel.suggestions,
                    focusedElement: $viewModel.focusedElement
                )
                // .animation(nil, value: viewModel.suggestions.count)
            }
        }
        .padding(8)
        .frame(minWidth: 320, maxWidth: 814, alignment: .leading)
        .background(theme.launcherMainBackground)
        .background(BlurEffectView(material: .popover, blendingMode: .withinWindow))
        .clipShape(ConditionallyConcentricRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            ConditionallyConcentricRectangle(cornerRadius: 18, style: .continuous)
                .stroke(
                    Color(match?.color ?? theme.foreground)
                        .opacity(match == nil ? 0.06 : 0.16),
                    lineWidth: 1
                )
                .padding(0.25)
        )
        .shadow(
            color: (match?.color ?? .black).opacity(match == nil ? 0 : 0.12),
            radius: 18, x: 0, y: 8
        )
        .shadow(
            color: Color.black.opacity(0.1),
            radius: 36, x: 0, y: 20
        )
    }

    private func getPlaceholder(match: LauncherMatch?) -> String {
        guard let match else {
            return L10n.string("Search the web or enter url...")
        }

        if let engine = viewModel.searchEngineService.getSearchEngine(byName: match.text) {
            return engine.isAIChat
                ? L10n.format("Ask %@", engine.name)
                : L10n.format("Search on %@", engine.name)
        }

        return L10n.format("Search on %@", match.text)
    }

    private func getIconName(match: LauncherMatch?, text: String) -> String {
        if match != nil {
            return "magnifyingglass"
        }
        return isValidURL(text) ? "globe" : "magnifyingglass"
    }
}
