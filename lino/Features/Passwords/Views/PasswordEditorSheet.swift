import SwiftData
import SwiftUI

enum PasswordEditorMode: Identifiable {
    case add(defaultContainerID: UUID?, defaultURLString: String? = nil)
    case edit(entry: SavedPasswordSummary, initialPassword: String)

    var id: String {
        switch self {
        case let .add(containerID, _):
            return "add-\(containerID?.uuidString ?? "default")"
        case let .edit(entry, _):
            return "edit-\(entry.id)"
        }
    }

    var isEditing: Bool {
        if case .edit = self { return true }
        return false
    }
}

struct PasswordEditorSheet: View {
    let mode: PasswordEditorMode
    let containers: [TabContainer]
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var passwordManager = PasswordManagerService.shared

    @State private var siteURLString: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var notes: String = ""
    @State private var selectedContainerID: UUID?
    @State private var isPasswordVisible: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(mode.isEditing ? L10n.string("Edit Password") : L10n.string("Add Password"))
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("Website"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("https://example.com", text: $siteURLString)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("Username"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField(L10n.string("Username or email"), text: $username)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("Password"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Group {
                            if isPasswordVisible {
                                TextField(L10n.string("Password"), text: $password)
                            } else {
                                SecureField(L10n.string("Password"), text: $password)
                            }
                        }
                        .textFieldStyle(.roundedBorder)

                        Button {
                            isPasswordVisible.toggle()
                        } label: {
                            Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(isPasswordVisible ? L10n.string("Hide password") : L10n.string("Reveal password"))

                        Button {
                            password = passwordManager.generateStrongPassword()
                            isPasswordVisible = true
                        } label: {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.string("Generate strong password"))
                    }
                }

                if !containers.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.string("Space"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker(
                            "",
                            selection: Binding(
                                get: { selectedContainerID ?? containers.first?.id },
                                set: { selectedContainerID = $0 }
                            )
                        ) {
                            ForEach(containers) { container in
                                Text("\(container.emoji) \(container.name)").tag(Optional(container.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("Notes"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField(L10n.string("Optional notes"), text: $notes)
                        .textFieldStyle(.roundedBorder)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(L10n.string("Cancel")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(mode.isEditing ? L10n.string("Save Changes") : L10n.string("Add Password")) {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(siteURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            loadInitialValues()
        }
    }

    private func loadInitialValues() {
        switch mode {
        case let .add(defaultContainerID, defaultURLString):
            siteURLString = defaultURLString ?? ""
            username = ""
            password = ""
            notes = ""
            selectedContainerID = defaultContainerID ?? containers.first?.id
        case let .edit(entry, initialPassword):
            siteURLString = entry.origin ?? "https://\(entry.host)"
            username = entry.username
            password = initialPassword
            notes = entry.notes ?? ""
            selectedContainerID = entry.containerID ?? containers.first?.id
        }
    }

    private func save() {
        guard let url = PasswordManagerService.normalizeWebURL(from: siteURLString) else {
            errorMessage = L10n.string("Please enter a valid website URL (for example, https://example.com).")
            return
        }
        guard !password.isEmpty else {
            errorMessage = L10n.string("Password cannot be empty.")
            return
        }

        let targetContainerID = selectedContainerID ?? containers.first?.id
        do {
            switch mode {
            case .add:
                try passwordManager.upsertCredential(
                    for: url,
                    username: username,
                    password: password,
                    notes: notes,
                    containerID: targetContainerID
                )
            case let .edit(entry, _):
                try passwordManager.updateCredential(
                    entry,
                    url: url,
                    username: username,
                    password: password,
                    notes: notes,
                    containerID: targetContainerID
                )
            }
            errorMessage = nil
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
