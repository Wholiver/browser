import AppKit
import Foundation

enum PasswordFormAction: String, Codable {
    case login
    case createAccount
}

enum PasswordAutofillFieldKind: String, Codable {
    case email
    case password
    case username
}

enum PasswordAutofillKeyCommand: String, Codable {
    case moveUp
    case moveDown
    case activate
    case dismiss
}

struct PasswordBridgeRect: Codable, Equatable {
    let originX: Double
    let originY: Double
    let width: Double
    let height: Double

    enum CodingKeys: String, CodingKey {
        case originX = "x"
        case originY = "y"
        case width
        case height
    }

    var cgRect: CGRect {
        CGRect(x: originX, y: originY, width: width, height: height)
    }
}

struct PasswordBridgeFocusPayload: Codable, Equatable {
    let fieldID: String
    let hostname: String
    let action: PasswordFormAction
    let fieldKind: PasswordAutofillFieldKind
    let usernameFieldID: String?
    let passwordFieldIDs: [String]
    let rect: PasswordBridgeRect
}

struct PasswordBridgeSubmitPayload: Codable, Equatable {
    let hostname: String
    let username: String
    let password: String
    let action: PasswordFormAction
}

enum PasswordAutofillSuggestion: Identifiable, Equatable {
    case generatedPassword(host: String, password: String)
    case savedCredential(SavedPasswordSummary)
    case email(PasswordEmailSuggestion)

    var id: String {
        switch self {
        case let .generatedPassword(_, password):
            return "generated-\(password)"
        case let .savedCredential(entry):
            return "saved-\(entry.id)"
        case let .email(suggestion):
            return "email-\(suggestion.id)"
        }
    }

    var host: String {
        switch self {
        case let .generatedPassword(host, _):
            return host
        case let .savedCredential(entry):
            return entry.host
        case let .email(suggestion):
            return suggestion.host
        }
    }
}

struct PasswordAutofillOverlayState: Equatable {
    let focus: PasswordBridgeFocusPayload
    let savedPasswordEntries: [SavedPasswordSummary]
    let emailSuggestions: [PasswordEmailSuggestion]
    let generatedPassword: String?
    let selectedSuggestionIndex: Int

    var suggestions: [PasswordAutofillSuggestion] {
        var items: [PasswordAutofillSuggestion] = []

        if let generatedPassword {
            items.append(.generatedPassword(host: focus.hostname, password: generatedPassword))
        }

        items.append(contentsOf: savedPasswordEntries.prefix(4).map(PasswordAutofillSuggestion.savedCredential))
        items.append(contentsOf: emailSuggestions.prefix(4).map(PasswordAutofillSuggestion.email))

        return items
    }
}

struct PendingPasswordSaveState: Equatable, Identifiable {
    let id: UUID
    let pageURL: URL
    let normalizedHost: String
    let username: String
    let password: String
    let isUpdate: Bool
    let isInsecurePage: Bool
    let existingEntryID: String?
    let createdAt: Date

    init(
        id: UUID = UUID(),
        pageURL: URL,
        normalizedHost: String,
        username: String,
        password: String,
        isUpdate: Bool,
        isInsecurePage: Bool,
        existingEntryID: String?,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.pageURL = pageURL
        self.normalizedHost = normalizedHost
        self.username = username
        self.password = password
        self.isUpdate = isUpdate
        self.isInsecurePage = isInsecurePage
        self.existingEntryID = existingEntryID
        self.createdAt = createdAt
    }
}

struct PasswordSavePromptDetails: Equatable {
    let title: String
    let message: String
    let confirmButtonTitle: String
    let neverButtonTitle: String
    let showsSecurityWarning: Bool
}

final class PasswordAutofillCoordinator {
    private enum PendingOverlaySelection {
        case waiting
        case credential(username: String, password: String, entry: SavedPasswordSummary, autoSubmit: Bool)
        case generatedPassword(password: String)
        case email(String)
        case stop
    }

    private struct StagedTwoStepUsername {
        let registrableDomain: String
        let username: String
        let capturedAt: Date
    }

    weak var tab: Tab?

    private let passwordManager: PasswordManagerService
    private let providers = PasswordManagerProviderRegistry.shared
    private let settings = SettingsStore.shared

    private var pendingSelection: PendingOverlaySelection = .stop
    private var stagedTwoStepUsername: StagedTwoStepUsername?
    private let twoStepRetentionInterval: TimeInterval = 180
    private let crossDomainSaveGraceInterval: TimeInterval = 15

    init(tab: Tab, passwordManager: PasswordManagerService = .shared) {
        self.tab = tab
        self.passwordManager = passwordManager
    }

    // MARK: - DuckDuckGo Autofill WebKit Bridge

    func handleAutofillMessage(
        name: String,
        body: Any,
        frameURL: URL?,
        pageURL: URL?,
        isMainFrame: Bool,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        let effectiveURL = frameURL ?? pageURL ?? tab?.url
        let dict = body as? [String: Any] ?? [:]

        switch name {
        case "getRuntimeConfiguration":
            let provider = providers.descriptor(for: settings.passwordManagerProvider)
            let isPrivate = tab?.isPrivate ?? false
            let isEnabled = settings.passwordsEnabled && !isPrivate && provider.usesBuiltInVault
            let json = DuckDuckGoAutofillScriptBuilder.makeRuntimeConfigurationJSON(
                isEnabled: isEnabled,
                isAutofillEnabled: isEnabled && settings.passwordAutofillEnabled && provider.usesBuiltInOverlay,
                isSaveEnabled: isEnabled && settings.passwordSavePromptsEnabled
            )
            replyHandler(json, nil)

        case "getAvailableInputTypes":
            let hasMatch: Bool = {
                guard settings.passwordsEnabled,
                      settings.passwordAutofillEnabled,
                      tab?.isPrivate == false,
                      let effectiveURL
                else {
                    return false
                }
                return !passwordManager.matchingEntries(for: effectiveURL, containerID: tab?.container.id).isEmpty
            }()
            let json = DuckDuckGoAutofillScriptBuilder.makeAvailableInputTypesJSON(hasCredentials: hasMatch)
            replyHandler(json, nil)

        case "showAutofillParent":
            Task { @MainActor [weak self] in
                self?.handleShowAutofillParent(dict, effectiveURL: effectiveURL)
            }
            replyHandler("{}", nil)

        case "closeAutofillParent":
            Task { @MainActor [weak self] in
                self?.dismissOverlay(notifyStop: true)
            }
            replyHandler("{}", nil)

        case "getSelectedCredentials":
            replyHandler(consumeSelectedCredentialsReply(), nil)

        case "storeFormData":
            Task { @MainActor [weak self] in
                self?.handleStoreFormData(dict, effectiveURL: effectiveURL)
            }
            replyHandler("{}", nil)

        case "pmHandlerOpenManagePasswords":
            Task { @MainActor [weak self] in
                self?.openPasswordsManager()
            }
            replyHandler("{}", nil)

        case "emailHandlerCheckAppSignedInStatus":
            replyHandler("{\"isAppSignedIn\":false}", nil)

        case "getIncontextSignupDismissedAt":
            replyHandler("{\"success\":{\"permanentlyDismissedAt\":null}}", nil)

        case "checkCredentialsProviderStatus":
            replyHandler("{\"success\":{\"credentialsProviderStatus\":\"unavailable\"}}", nil)

        default:
            replyHandler("{}", nil)
        }
    }

    // MARK: - Navigation Lifecycle

    func handleNavigationStarted(to nextURL: URL?) {
        clearAutofillState()

        guard let pending = tab?.pendingPasswordSave else { return }
        guard let nextURL, let nextHost = PasswordManagerService.normalizedHost(from: nextURL) else {
            return
        }

        let sameDomain = PasswordManagerService.registrableDomain(for: nextHost)
            == PasswordManagerService.registrableDomain(for: pending.normalizedHost)
        let age = Date().timeIntervalSince(pending.createdAt)
        if !sameDomain && age > crossDomainSaveGraceInterval {
            Task { @MainActor [weak self] in
                self?.dismissPendingSave()
            }
        }
    }

    // MARK: - Overlay Actions

    func dismissOverlay(notifyStop: Bool = true) {
        if notifyStop {
            pendingSelection = .stop
        }
        if tab?.passwordOverlayState != nil {
            tab?.passwordOverlayState = nil
        }
    }

    func clearAutofillState() {
        pendingSelection = .stop
        if tab?.passwordOverlayState != nil {
            tab?.passwordOverlayState = nil
        }
        if tab?.passwordTriggerOverlayState != nil {
            tab?.passwordTriggerOverlayState = nil
        }
    }

    func presentTriggerOverlay() {
        guard let overlay = tab?.passwordTriggerOverlayState else { return }
        tab?.passwordOverlayState = overlay
    }

    func autofill(_ entry: SavedPasswordSummary, for overlay: PasswordAutofillOverlayState) {
        guard let password = try? passwordManager.revealPassword(for: entry) else {
            dismissOverlay(notifyStop: true)
            return
        }

        let shouldAutoSubmit = overlay.focus.action == .login && settings.passwordAutofillSubmitEnabled
        pendingSelection = .credential(
            username: entry.username,
            password: password,
            entry: entry,
            autoSubmit: shouldAutoSubmit
        )
        passwordManager.markUsed(entry)
        dismissOverlay(notifyStop: false)
    }

    func fillGeneratedPassword(for overlay: PasswordAutofillOverlayState) {
        guard let generatedPassword = overlay.generatedPassword else {
            dismissOverlay(notifyStop: true)
            return
        }

        pendingSelection = .generatedPassword(password: generatedPassword)
        dismissOverlay(notifyStop: false)
    }

    func fillEmailSuggestion(_ suggestion: PasswordEmailSuggestion, for overlay: PasswordAutofillOverlayState) {
        guard overlay.focus.fieldKind == .email else {
            dismissOverlay(notifyStop: true)
            return
        }

        pendingSelection = .email(suggestion.email)
        dismissOverlay(notifyStop: false)
    }

    func updateSelection(to index: Int, for overlay: PasswordAutofillOverlayState) {
        let boundedIndex = boundedSelectionIndex(index, for: overlay)
        applySelectionIndex(boundedIndex, forFieldID: overlay.focus.fieldID)
    }

    func moveSelection(by delta: Int) {
        guard let overlay = tab?.passwordOverlayState else { return }
        let suggestionCount = overlay.suggestions.count
        guard suggestionCount > 0 else { return }

        let nextIndex = min(max(overlay.selectedSuggestionIndex + delta, 0), suggestionCount - 1)
        applySelectionIndex(nextIndex, forFieldID: overlay.focus.fieldID)
    }

    func activateCurrentSelection() {
        guard let overlay = tab?.passwordOverlayState,
              overlay.suggestions.indices.contains(overlay.selectedSuggestionIndex)
        else {
            return
        }

        switch overlay.suggestions[overlay.selectedSuggestionIndex] {
        case .generatedPassword:
            fillGeneratedPassword(for: overlay)
        case let .savedCredential(entry):
            autofill(entry, for: overlay)
        case let .email(suggestion):
            fillEmailSuggestion(suggestion, for: overlay)
        }
    }

    @MainActor
    func openPasswordsManager() {
        openPasswordsWindow()
        dismissOverlay(notifyStop: true)
    }

    // MARK: - Non-Blocking Save / Update Flow

    @MainActor
    func commitPendingSave(username: String, password: String) -> Swift.Result<Void, Error> {
        guard let pending = tab?.pendingPasswordSave else {
            return .failure(PasswordManagerError.invalidCredentialOrigin)
        }
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty else {
            return .failure(PasswordManagerError.invalidStoredPassword)
        }

        do {
            try passwordManager.upsertCredential(
                for: pending.pageURL,
                username: trimmedUsername,
                password: password,
                containerID: tab?.container.id
            )
            tab?.pendingPasswordSave = nil
            tab?.isPasswordSavePopoverPresented = false
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    @MainActor
    func dismissPendingSave() {
        tab?.pendingPasswordSave = nil
        tab?.isPasswordSavePopoverPresented = false
    }

    @MainActor
    func suppressPromptsForPendingSite() {
        if let host = tab?.pendingPasswordSave?.normalizedHost {
            settings.suppressPasswordSavePrompts(for: host)
        }
        dismissPendingSave()
    }

    // MARK: - DuckDuckGo Payload Handlers

    @MainActor
    private func handleShowAutofillParent(_ dict: [String: Any], effectiveURL: URL?) {
        let provider = providers.descriptor(for: settings.passwordManagerProvider)
        guard settings.passwordsEnabled,
              settings.passwordAutofillEnabled,
              provider.usesBuiltInOverlay,
              tab?.isPrivate == false,
              let effectiveURL,
              let normalizedHost = PasswordManagerService.normalizedHost(from: effectiveURL)
        else {
            clearAutofillState()
            return
        }

        let contextJSON = dict["serializedInputContext"] as? String
        let contextDict: [String: Any] = {
            guard let contextJSON,
                  let data = contextJSON.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                return [:]
            }
            return parsed
        }()

        let inputType = (contextDict["inputType"] as? String) ?? "credentials.password"
        let action: PasswordFormAction = inputType == "credentials.password.new" ? .createAccount : .login
        let fieldKind: PasswordAutofillFieldKind = {
            if inputType.contains("password") {
                return .password
            }
            if inputType.contains("email") {
                return .email
            }
            return .username
        }()

        var generatedPassword: String?
        if action == .createAccount {
            if let creds = contextDict["credentials"] as? [[String: Any]],
               let firstPassword = creds.first?["password"] as? String,
               !firstPassword.isEmpty
            {
                generatedPassword = firstPassword
            } else {
                generatedPassword = passwordManager.generateStrongPassword()
            }
        }

        let rect = computeOverlayRect(from: dict)
        let focus = PasswordBridgeFocusPayload(
            fieldID: "ddg-\(UUID().uuidString)",
            hostname: normalizedHost,
            action: action,
            fieldKind: fieldKind,
            usernameFieldID: nil,
            passwordFieldIDs: [],
            rect: rect
        )

        let suggestions = Self.resolveSuggestions(
            for: focus,
            matchingEntries: passwordManager.matchingEntries(for: effectiveURL, containerID: tab?.container.id),
            emailSuggestions: passwordManager.emailSuggestions(for: tab?.container.id),
            generatedPassword: generatedPassword
        )

        guard !suggestions.suggestions.isEmpty else {
            clearAutofillState()
            return
        }

        pendingSelection = .waiting
        tab?.passwordOverlayState = suggestions
    }

    @MainActor
    private func computeOverlayRect(from dict: [String: Any]) -> PasswordBridgeRect {
        let wasFromClick = (dict["wasFromClick"] as? Bool) ?? false
        let rawLeft = (dict["inputLeft"] as? NSNumber)?.doubleValue ?? 0
        let rawTop = (dict["inputTop"] as? NSNumber)?.doubleValue ?? 0
        let width = max(120, (dict["inputWidth"] as? NSNumber)?.doubleValue ?? 240)
        let height = max(24, (dict["inputHeight"] as? NSNumber)?.doubleValue ?? 36)

        if wasFromClick, let mouseCSS = tab?.browserPage?.mouseLocationInWebViewCSSCoordinates() {
            return PasswordBridgeRect(
                originX: max(0, Double(mouseCSS.x) + rawLeft),
                originY: max(0, Double(mouseCSS.y) + rawTop),
                width: width,
                height: height
            )
        }

        return PasswordBridgeRect(
            originX: max(0, rawLeft),
            originY: max(0, rawTop),
            width: width,
            height: height
        )
    }

    private func consumeSelectedCredentialsReply() -> String {
        switch pendingSelection {
        case .waiting:
            return "{\"type\":\"none\"}"

        case .stop:
            return "{\"type\":\"stop\"}"

        case let .credential(username, password, _, autoSubmit):
            pendingSelection = .stop
            if autoSubmit {
                scheduleAutoSubmitIfEnabled()
            }
            let payload: [String: Any] = [
                "type": "ok",
                "configType": "credentials",
                "data": [
                    "username": username,
                    "password": password
                ]
            ]
            return DuckDuckGoAutofillScriptBuilder.encodeJSONString(payload) ?? "{\"type\":\"stop\"}"

        case let .generatedPassword(password):
            pendingSelection = .stop
            let payload: [String: Any] = [
                "type": "ok",
                "configType": "credentials",
                "data": [
                    "password": password,
                    "autogenerated": true
                ]
            ]
            return DuckDuckGoAutofillScriptBuilder.encodeJSONString(payload) ?? "{\"type\":\"stop\"}"

        case let .email(email):
            pendingSelection = .stop
            let payload: [String: Any] = [
                "type": "ok",
                "configType": "email",
                "data": [
                    "email": email
                ]
            ]
            return DuckDuckGoAutofillScriptBuilder.encodeJSONString(payload) ?? "{\"type\":\"stop\"}"
        }
    }

    private func scheduleAutoSubmitIfEnabled() {
        guard settings.passwordAutofillSubmitEnabled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            let script = """
            (function() {
                const active = document.activeElement;
                const form = (active && active.form) || (active && active.closest && active.closest('form'));
                if (!form) return;
                if (typeof form.requestSubmit === 'function') {
                    form.requestSubmit();
                    return;
                }
                const submitBtn = form.querySelector('button[type="submit"], input[type="submit"]');
                if (submitBtn && typeof submitBtn.click === 'function') {
                    submitBtn.click();
                    return;
                }
                form.submit();
            })();
            """
            self?.tab?.browserPage?.evaluateAutofillJavaScript(script, completion: nil)
        }
    }

    @MainActor
    func handleStoreFormData(_ dict: [String: Any], effectiveURL: URL?) {
        let provider = providers.descriptor(for: settings.passwordManagerProvider)
        guard settings.passwordsEnabled,
              settings.passwordSavePromptsEnabled,
              provider.usesBuiltInVault,
              tab?.isPrivate == false,
              let effectiveURL,
              let normalizedHost = PasswordManagerService.normalizedHost(from: effectiveURL)
        else {
            return
        }

        guard settings.allowsPasswordSavePrompts(for: normalizedHost) else {
            return
        }

        guard let credentials = dict["credentials"] as? [String: Any] else {
            return
        }

        let rawUsername = (credentials["username"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPassword = (credentials["password"] as? String ?? "")
        let registrableDomain = PasswordManagerService.registrableDomain(for: normalizedHost)

        // Two-step login step 1: cache username until password step submits on the same registrable domain.
        if rawPassword.isEmpty {
            if !rawUsername.isEmpty {
                stagedTwoStepUsername = StagedTwoStepUsername(
                    registrableDomain: registrableDomain,
                    username: rawUsername,
                    capturedAt: Date()
                )
            }
            return
        }

        var resolvedUsername = rawUsername
        if resolvedUsername.isEmpty,
           let staged = stagedTwoStepUsername,
           staged.registrableDomain == registrableDomain,
           Date().timeIntervalSince(staged.capturedAt) <= twoStepRetentionInterval
        {
            resolvedUsername = staged.username
        }
        stagedTwoStepUsername = nil

        let existingEntries = passwordManager.matchingEntries(for: effectiveURL, containerID: tab?.container.id)
        let matchingEntry = existingEntries.first { $0.username == resolvedUsername }
            ?? (resolvedUsername.isEmpty && existingEntries.count == 1 ? existingEntries.first : nil)

        if let matchingEntry,
           let storedPassword = try? passwordManager.revealPassword(for: matchingEntry),
           storedPassword == rawPassword
        {
            return
        }

        let isInsecure = effectiveURL.scheme?.localizedCaseInsensitiveCompare("http") == .orderedSame
            && normalizedHost != "localhost"
            && normalizedHost != "127.0.0.1"

        let pending = PendingPasswordSaveState(
            pageURL: effectiveURL,
            normalizedHost: normalizedHost,
            username: resolvedUsername.isEmpty ? (matchingEntry?.username ?? "") : resolvedUsername,
            password: rawPassword,
            isUpdate: matchingEntry != nil,
            isInsecurePage: isInsecure,
            existingEntryID: matchingEntry?.id
        )

        tab?.pendingPasswordSave = pending
        tab?.isPasswordSavePopoverPresented = true
    }

    // MARK: - Selection State Helpers

    private func overlayState(
        _ overlay: PasswordAutofillOverlayState,
        updatingSelectionIndexTo selectionIndex: Int
    ) -> PasswordAutofillOverlayState {
        PasswordAutofillOverlayState(
            focus: overlay.focus,
            savedPasswordEntries: overlay.savedPasswordEntries,
            emailSuggestions: overlay.emailSuggestions,
            generatedPassword: overlay.generatedPassword,
            selectedSuggestionIndex: selectionIndex
        )
    }

    private func applySelectionIndex(_ selectionIndex: Int, forFieldID fieldID: String) {
        if let overlay = tab?.passwordOverlayState,
           overlay.focus.fieldID == fieldID
        {
            tab?.passwordOverlayState = overlayState(overlay, updatingSelectionIndexTo: selectionIndex)
        }

        if let triggerOverlay = tab?.passwordTriggerOverlayState,
           triggerOverlay.focus.fieldID == fieldID
        {
            tab?.passwordTriggerOverlayState = overlayState(triggerOverlay, updatingSelectionIndexTo: selectionIndex)
        }
    }

    private func boundedSelectionIndex(_ selectionIndex: Int, for overlay: PasswordAutofillOverlayState) -> Int {
        let suggestionCount = overlay.suggestions.count
        guard suggestionCount > 0 else { return -1 }
        return min(max(selectionIndex, 0), suggestionCount - 1)
    }

    // MARK: - Pure Helpers (Preserved for Unit Testing)

    static func savePromptDetails(
        for pageURL: URL,
        username: String,
        normalizedHost: String,
        isUpdate: Bool
    ) -> PasswordSavePromptDetails {
        let accountLabel = username.isEmpty ? normalizedHost : username
        let isInsecurePage = pageURL.scheme?.localizedCaseInsensitiveCompare("http") == .orderedSame

        if isInsecurePage {
            let actionTitle = isUpdate
                ? L10n.string("Update Password on Insecure Page")
                : L10n.string("Save Password on Insecure Page")
            let buttonTitle = isUpdate ? L10n.string("Update Anyway") : L10n.string("Save Anyway")
            let message = isUpdate
                ? L10n.format("This page uses an insecure connection (http://), so other people on the network may be able to read the password. Do you still want to update the password for %@?", accountLabel)
                : L10n.format("This page uses an insecure connection (http://), so other people on the network may be able to read the password. Do you still want to save the password for %@?", accountLabel)
            return PasswordSavePromptDetails(
                title: actionTitle,
                message: message,
                confirmButtonTitle: buttonTitle,
                neverButtonTitle: L10n.string("Never on This Site"),
                showsSecurityWarning: true
            )
        }

        let title = isUpdate ? L10n.string("Update Password") : L10n.string("Save Password")
        let message = isUpdate
            ? L10n.format("Update the saved password for %@?", accountLabel)
            : L10n.format("Save the password for %@?", accountLabel)

        return PasswordSavePromptDetails(
            title: title,
            message: message,
            confirmButtonTitle: title,
            neverButtonTitle: L10n.string("Never on This Site"),
            showsSecurityWarning: false
        )
    }

    static func resolveSuggestions(
        for focus: PasswordBridgeFocusPayload,
        matchingEntries: [SavedPasswordSummary],
        emailSuggestions: [PasswordEmailSuggestion],
        generatedPassword: String?
    ) -> PasswordAutofillOverlayState {
        let savedPasswordEntries: [SavedPasswordSummary]
        let filteredEmailSuggestions: [PasswordEmailSuggestion]
        let filteredGeneratedPassword: String?

        switch (focus.action, focus.fieldKind) {
        case (.createAccount, .password):
            savedPasswordEntries = []
            filteredEmailSuggestions = []
            filteredGeneratedPassword = generatedPassword
        case (.createAccount, .email):
            savedPasswordEntries = []
            filteredEmailSuggestions = emailSuggestions
            filteredGeneratedPassword = nil
        case (.createAccount, .username):
            savedPasswordEntries = []
            filteredEmailSuggestions = []
            filteredGeneratedPassword = nil
        case (.login, _):
            savedPasswordEntries = matchingEntries
            filteredEmailSuggestions = []
            filteredGeneratedPassword = nil
        }

        return PasswordAutofillOverlayState(
            focus: focus,
            savedPasswordEntries: savedPasswordEntries,
            emailSuggestions: filteredEmailSuggestions,
            generatedPassword: filteredGeneratedPassword,
            selectedSuggestionIndex: (savedPasswordEntries.isEmpty && filteredEmailSuggestions
                .isEmpty && filteredGeneratedPassword == nil) ? -1 : 0
        )
    }
}
