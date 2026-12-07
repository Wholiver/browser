import AppKit
import SwiftUI

struct SearchEngineSettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @StateObject private var searchEngineService = SearchEngineService()

    @State private var showingAddForm = false
    @State private var newEngineName = ""
    @State private var newEngineURL = ""
    @State private var newEngineAliases = ""
    @State private var newEngineIsAI = false

    private var isValidURL: Bool {
        newEngineURL
            .contains("{query}")
            && URL(string: newEngineURL.replacingOccurrences(of: "{query}", with: "test")) != nil
    }

    var body: some View {
        SettingsSection {
            SettingsCard {
                HStack {
                    Text("Search Engine Library")
                        .font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    VellumButton(
                        label: showingAddForm ? "Cancel" : "Add Custom Engine",
                        variant: .secondary,
                        size: .sm
                    ) {
                        if showingAddForm {
                            cancelForm()
                        } else {
                            showingAddForm = true
                        }
                    }
                }
            }

            if showingAddForm {
                SettingsCard(header: "Add New Search Engine") {
                    VStack(alignment: .leading, spacing: 10) {
                        VellumInput(
                            text: $newEngineName,
                            placeholder: "Search Engine Name",
                            label: "Name:",
                            size: .sm
                        )

                        VellumInput(
                            text: $newEngineURL,
                            placeholder: "https://example.com/search?q={query}",
                            label: "URL:",
                            error: (!newEngineURL.isEmpty && !isValidURL)
                                ? "URL must contain {query} and be a valid URL"
                                : nil,
                            size: .sm
                        )

                        VellumInput(
                            text: $newEngineAliases,
                            placeholder: "e.g., ddg, duck",
                            label: "Aliases:",
                            size: .sm
                        )

                        SettingsToggleRow(title: "AI Chat Engine", isOn: $newEngineIsAI)

                        HStack {
                            Spacer()
                            VellumButton(label: "Cancel", variant: .secondary, size: .sm) {
                                cancelForm()
                            }
                            VellumButton(
                                label: "Save",
                                variant: .default,
                                size: .sm,
                                isDisabled: newEngineName.isEmpty || !isValidURL
                            ) {
                                saveSearchEngine()
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(.top, 4)
                }
            }

            SettingsCard(header: "Default Engines", showDivider: false) {
                // Conventional Search Engines
                let conventionalEngines = searchEngineService.builtInSearchEngines.filter {
                    !$0.isAIChat
                }
                if !conventionalEngines.isEmpty {
                    Text("Conventional Search Engines")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)

                    ForEach(conventionalEngines, id: \.name) { engine in
                        BuiltInSearchEngineRow(
                            engine: engine,
                            isDefault: settings.globalDefaultSearchEngine
                                == engine
                                .name
                                || (settings.globalDefaultSearchEngine == nil
                                    && engine.name == "Google"
                                ),
                            onSetAsDefault: {
                                if engine.name == "Google" {
                                    settings.globalDefaultSearchEngine = nil
                                } else {
                                    settings.globalDefaultSearchEngine = engine.name
                                }
                            }
                        )
                    }
                }

                // AI Search Engines
                let aiEngines = searchEngineService.builtInSearchEngines.filter(\.isAIChat)
                if !aiEngines.isEmpty {
                    Text("AI Search Engines")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .padding(.bottom, 4)

                    ForEach(aiEngines, id: \.name) { engine in
                        BuiltInSearchEngineRow(
                            engine: engine,
                            isDefault: settings.globalDefaultSearchEngine == engine.name,
                            onSetAsDefault: {
                                settings.globalDefaultSearchEngine = engine.name
                            }
                        )
                    }
                }

                if !settings.customSearchEngines.isEmpty {
                    Divider()

                    Text("Custom Search Engines")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }

                // Custom search engines
                ForEach(settings.customSearchEngines) { engine in
                    CustomSearchEngineRow(
                        engine: engine,
                        onDelete: {
                            if settings.globalDefaultSearchEngine == engine.name {
                                settings.globalDefaultSearchEngine = nil
                            }
                            settings.removeCustomSearchEngine(withId: engine.id)
                        },
                        onSetAsDefault: {
                            settings.globalDefaultSearchEngine = engine.name
                        },
                        onEdit: {},
                        isDefault: settings.globalDefaultSearchEngine == engine.name,
                        settings: settings
                    )
                }
            }
        }
    }

    private func clearForm() {
        newEngineName = ""
        newEngineURL = ""
        newEngineAliases = ""
        newEngineIsAI = false
    }

    private func cancelForm() {
        clearForm()
        showingAddForm = false
    }

    private func populateForm(with engine: CustomSearchEngine) {
        newEngineName = engine.name
        newEngineURL = engine.searchURL
        newEngineAliases = engine.aliases.joined(separator: ", ")
        showingAddForm = false
    }

    private func saveSearchEngine() {
        let aliasesList =
            newEngineAliases
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

        CustomSearchEngine.createWithFavicon(
            name: newEngineName,
            searchURL: newEngineURL,
            aliases: aliasesList,
            isAIChat: newEngineIsAI
        ) { [weak settings] engine in
            settings?.addCustomSearchEngine(engine)
        }

        clearForm()
        showingAddForm = false
    }
}

struct BuiltInSearchEngineRow: View {
    let engine: SearchEngine
    let isDefault: Bool
    let onSetAsDefault: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: onSetAsDefault) {
            HStack(spacing: 10) {
                if !engine.icon.isEmpty, NSImage(named: engine.icon) != nil {
                    Image(engine.icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                } else {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(engine.color.opacity(0.88))
                        .frame(width: 16, height: 16)
                        .overlay(
                            Text(String(engine.name.first ?? "S"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                        )
                }

                Text(engine.name)
                    .font(.system(size: 13, weight: isDefault ? .medium : .regular))
                    .foregroundStyle(theme.foreground)

                Spacer()

                if isDefault {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.accent)
                } else if isHovered {
                    Text("Default")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedForeground)
                }
            }
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

struct CustomSearchEngineRow: View {
    let engine: CustomSearchEngine
    let onDelete: () -> Void
    let onSetAsDefault: () -> Void
    let onEdit: () -> Void
    let isDefault: Bool
    let settings: SettingsStore

    @State private var isEditing = false
    @State private var editName = ""
    @State private var editURL = ""
    @State private var editAliases = ""
    @State private var editIsAI = false

    private var isValidEditURL: Bool {
        editURL.contains("{query}")
            && URL(string: editURL.replacingOccurrences(of: "{query}", with: "test")) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if isEditing {
                // Inline edit form
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        // Favicon
                        Group {
                            if let favicon = engine.favicon {
                                Image(nsImage: favicon)
                                    .resizable()
                                    .frame(width: 16, height: 16)
                            } else {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color.gray.opacity(0.3))
                                    .frame(width: 16, height: 16)
                            }
                        }

                        Text("Edit Search Engine")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Spacer()
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Name:")
                                .frame(width: 80, alignment: .leading)
                            TextField("Search Engine Name", text: $editName)
                        }

                        HStack {
                            Text("URL:")
                                .frame(width: 80, alignment: .leading)
                            VStack(alignment: .leading, spacing: 4) {
                                TextField("https://example.com/search?q={query}", text: $editURL)
                                if !editURL.isEmpty, !isValidEditURL {
                                    Text("URL must contain {query} and be a valid URL")
                                        .foregroundColor(.red)
                                        .font(.caption)
                                }
                            }
                        }

                        HStack {
                            Text("Aliases:")
                                .frame(width: 80, alignment: .leading)
                            TextField("e.g., ddg, duck", text: $editAliases)
                        }

                        HStack {
                            Text("Type:")
                                .frame(width: 80, alignment: .leading)
                            Toggle("AI Chat Engine", isOn: $editIsAI)
                        }

                        HStack {
                            Spacer()
                            Button("Cancel") {
                                cancelEdit()
                            }
                            Button("Update") {
                                saveEdit()
                            }
                            .disabled(editName.isEmpty || !isValidEditURL)
                        }
                    }
                }
                .padding(12)
                .background(Color(.controlBackgroundColor).opacity(0.5))
                .cornerRadius(8)
            } else {
                // Normal display
                HStack(spacing: 10) {
                    Button(action: onSetAsDefault) {
                        HStack(spacing: 10) {
                            if let favicon = engine.favicon {
                                Image(nsImage: favicon)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 16, height: 16)
                            } else {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.gray.opacity(0.35))
                                    .frame(width: 16, height: 16)
                            }

                            Text(engine.name)
                                .font(.system(size: 13, weight: isDefault ? .medium : .regular))

                            if engine.isAIChat {
                                Text("AI")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if isDefault {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 4) {
                        SettingsInlineIconButton(systemName: "pencil", helpText: "Edit") {
                            startEdit()
                        }
                        SettingsInlineIconButton(systemName: "trash", helpText: "Delete", tint: .red.opacity(0.85)) {
                            onDelete()
                        }
                    }
                }
                .frame(minHeight: 26)
            }
        }
        .onAppear {
            populateEditFields()
        }
    }

    private func startEdit() {
        populateEditFields()
        isEditing = true
    }

    private func cancelEdit() {
        isEditing = false
        populateEditFields()
    }

    private func populateEditFields() {
        editName = engine.name
        editURL = engine.searchURL
        editAliases = engine.aliases.joined(separator: ", ")
        editIsAI = engine.isAIChat
    }

    private func saveEdit() {
        let aliasesList =
            editAliases
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

        if editURL != engine.searchURL {
            CustomSearchEngine.createWithFavicon(
                id: engine.id,
                name: editName,
                searchURL: editURL,
                aliases: aliasesList,
                isAIChat: editIsAI
            ) { [weak settings] updatedEngine in
                settings?.updateCustomSearchEngine(updatedEngine)
            }
        } else {
            let updatedEngine = CustomSearchEngine(
                id: engine.id,
                name: editName,
                searchURL: editURL,
                aliases: aliasesList,
                faviconData: engine.faviconData,
                faviconBackgroundColorData: engine.faviconBackgroundColorData,
                isAIChat: editIsAI
            )
            settings.updateCustomSearchEngine(updatedEngine)
        }

        isEditing = false
    }
}
