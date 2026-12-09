import AppKit
import Foundation
import LocalAuthentication
import Security
import SwiftData

struct SavedPasswordMetadata: Codable, Hashable {
    var id: String
    var origin: String?
    var host: String
    var username: String
    var createdAt: Date
    var updatedAt: Date
    var lastUsedAt: Date?
    var containerID: UUID?
    var notes: String?

    init(
        id: String,
        origin: String? = nil,
        host: String,
        username: String,
        createdAt: Date,
        updatedAt: Date,
        lastUsedAt: Date? = nil,
        containerID: UUID? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.origin = origin
        self.host = host
        self.username = username
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
        self.containerID = containerID
        self.notes = notes
    }
}

struct SavedPasswordSummary: Identifiable, Hashable {
    let metadata: SavedPasswordMetadata
    let persistentReference: Data

    var id: String {
        metadata.id
    }

    var host: String {
        metadata.host
    }

    var origin: String? {
        metadata.origin
    }

    var username: String {
        metadata.username
    }

    var createdAt: Date {
        metadata.createdAt
    }

    var updatedAt: Date {
        metadata.updatedAt
    }

    var lastUsedAt: Date? {
        metadata.lastUsedAt
    }

    var containerID: UUID? {
        metadata.containerID
    }

    var notes: String? {
        metadata.notes
    }

    var displayUsername: String {
        username.isEmpty ? "No username" : username
    }
}

struct PasswordEmailSuggestion: Identifiable, Hashable {
    let email: String
    let host: String
    let lastUsedAt: Date?
    let updatedAt: Date

    var id: String {
        email.lowercased()
    }
}

final class PasswordManagerService: ObservableObject {
    static let shared = PasswordManagerService()

    @Published private(set) var entries: [SavedPasswordSummary] = []
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var isSessionUnlocked: Bool = false
    @Published private(set) var lastKeychainUsedLocalFallback: Bool = false

    private let serviceName: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let loadLock = NSLock()
    private let sessionLock = NSLock()
    private var cachedEntries: [SavedPasswordSummary] = []
    private var hasLoadedOnce = false
    private var sessionUnlockedUntil: Date?

    var unlockSessionDuration: TimeInterval = 300
    var authenticationEvaluator: ((String) async -> Bool)?
    var nowProvider: () -> Date = { Date() }

    init(serviceName: String = "com.vellumbrowser.app.passwords", preload: Bool = true) {
        self.serviceName = serviceName
        if preload {
            // Preload Keychain entries off the main thread so first tab creation never stalls on Keychain IPC
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.ensureLoaded()
            }
        }
    }

    var hasActiveUnlockSession: Bool {
        sessionLock.lock()
        let until = sessionUnlockedUntil
        sessionLock.unlock()
        guard let until else { return false }
        let isActive = nowProvider() < until
        if !isActive {
            lockSession()
        }
        return isActive
    }

    func lockSession() {
        sessionLock.lock()
        sessionUnlockedUntil = nil
        sessionLock.unlock()

        if Thread.isMainThread {
            isSessionUnlocked = false
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.isSessionUnlocked = false
            }
        }
    }

    private func ensureLoaded() {
        loadLock.lock()
        let alreadyLoaded = hasLoadedOnce
        loadLock.unlock()
        guard !alreadyLoaded else { return }
        refresh()
    }

    func refresh() {
        do {
            let loadedEntries = try loadEntries()
            let finalEntries: [SavedPasswordSummary]
            if try migrateLegacyEntriesIfNeeded(loadedEntries) {
                finalEntries = try loadEntries()
            } else {
                finalEntries = loadedEntries
            }
            loadLock.lock()
            cachedEntries = finalEntries
            hasLoadedOnce = true
            loadLock.unlock()
            if Thread.isMainThread {
                entries = finalEntries
                lastErrorMessage = nil
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.entries = finalEntries
                    self?.lastErrorMessage = nil
                }
            }
        } catch {
            loadLock.lock()
            cachedEntries = []
            hasLoadedOnce = true
            loadLock.unlock()
            let message = error.localizedDescription
            if Thread.isMainThread {
                entries = []
                lastErrorMessage = message
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.entries = []
                    self?.lastErrorMessage = message
                }
            }
        }
    }

    func matchingEntries(for url: URL) -> [SavedPasswordSummary] {
        matchingEntries(for: url, containerID: nil)
    }

    func matchingEntries(for url: URL, containerID: UUID?) -> [SavedPasswordSummary] {
        guard let origin = Self.normalizedOrigin(from: url),
              let host = Self.normalizedHost(from: url)
        else {
            return []
        }

        let isSecureDefaultPort = Self.isSecureDefaultPort(url)
        let targetDomain = Self.registrableDomain(for: host)
        let alternateHost = host.hasPrefix("www.")
            ? String(host.dropFirst(4))
            : "www.\(host)"

        return scopedEntries(for: containerID)
            .compactMap { entry -> (entry: SavedPasswordSummary, rank: Int)? in
                if entry.origin == origin {
                    return (entry, 0)
                }

                let entryHost = Self.normalizeHost(entry.host)
                if isSecureDefaultPort {
                    let entryIsSecure = entry.origin == nil || entry.origin?.lowercased().hasPrefix("https://") == true
                    guard entryIsSecure else { return nil }

                    if entryHost == host || entryHost == alternateHost {
                        return (entry, 1)
                    }

                    if !targetDomain.isEmpty,
                       Self.registrableDomain(for: entryHost) == targetDomain
                    {
                        return (entry, 2)
                    }
                }

                return nil
            }
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank {
                    return lhs.rank < rhs.rank
                }
                let lhsDate = lhs.entry.lastUsedAt ?? lhs.entry.updatedAt
                let rhsDate = rhs.entry.lastUsedAt ?? rhs.entry.updatedAt
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return lhs.entry.displayUsername.localizedCaseInsensitiveCompare(rhs.entry.displayUsername) == .orderedAscending
            }
            .map(\.entry)
    }

    func emailSuggestions(limit: Int = 4) -> [PasswordEmailSuggestion] {
        emailSuggestions(for: nil, limit: limit)
    }

    func emailSuggestions(for containerID: UUID?, limit: Int = 4) -> [PasswordEmailSuggestion] {
        var seenEmails = Set<String>()

        return scopedEntries(for: containerID)
            .sorted {
                let lhsDate = $0.lastUsedAt ?? $0.updatedAt
                let rhsDate = $1.lastUsedAt ?? $1.updatedAt
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return $0.displayUsername.localizedCaseInsensitiveCompare($1.displayUsername) == .orderedAscending
            }
            .compactMap { entry -> PasswordEmailSuggestion? in
                let trimmedEmail = entry.username.trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.looksLikeEmail(trimmedEmail) else {
                    return nil
                }

                let normalizedEmail = trimmedEmail.lowercased()
                guard seenEmails.insert(normalizedEmail).inserted else {
                    return nil
                }

                return PasswordEmailSuggestion(
                    email: trimmedEmail,
                    host: entry.host,
                    lastUsedAt: entry.lastUsedAt,
                    updatedAt: entry.updatedAt
                )
            }
            .prefix(limit)
            .map(\.self)
    }

    func entries(for containerID: UUID?) -> [SavedPasswordSummary] {
        scopedEntries(for: containerID)
    }

    func revealPassword(for entry: SavedPasswordSummary) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecValuePersistentRef as String: entry.persistentReference,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess else {
            throw PasswordManagerError.keychainStatus(status)
        }

        guard let data = result as? Data,
              let password = String(data: data, encoding: .utf8)
        else {
            throw PasswordManagerError.invalidStoredPassword
        }

        return password
    }

    func upsertCredential(for url: URL, username: String, password: String) throws {
        try upsertCredential(for: url, username: username, password: password, notes: nil, containerID: nil)
    }

    func upsertCredential(
        for url: URL,
        username: String,
        password: String,
        notes: String? = nil,
        containerID: UUID?
    ) throws {
        guard let normalizedOrigin = Self.normalizedOrigin(from: url),
              let normalizedHost = Self.normalizedHost(from: url)
        else {
            throw PasswordManagerError.invalidCredentialOrigin
        }
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveNotes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil
        let now = nowProvider()

        do {
            if let existing = scopedEntries(for: containerID, includeLegacyFallback: true).first(where: {
                let originMatches = $0.origin == normalizedOrigin
                let legacyHostMatches = $0.origin == nil && Self.normalizeHost($0.host) == normalizedHost
                return (originMatches || legacyHostMatches) && $0.username == trimmedUsername
            }) {
                let metadata = SavedPasswordMetadata(
                    id: existing.id,
                    origin: normalizedOrigin,
                    host: normalizedHost,
                    username: trimmedUsername,
                    createdAt: existing.createdAt,
                    updatedAt: now,
                    lastUsedAt: existing.lastUsedAt,
                    containerID: containerID ?? existing.containerID,
                    notes: effectiveNotes ?? existing.notes
                )

                let attributes: [String: Any] = try [
                    kSecAttrGeneric as String: encode(metadata: metadata),
                    kSecAttrLabel as String: normalizedHost,
                    kSecAttrComment as String: trimmedUsername,
                    kSecValueData as String: Data(password.utf8)
                ]

                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecValuePersistentRef as String: existing.persistentReference
                ]

                let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
                guard status == errSecSuccess else {
                    throw PasswordManagerError.keychainStatus(status)
                }
            } else {
                let metadata = SavedPasswordMetadata(
                    id: UUID().uuidString,
                    origin: normalizedOrigin,
                    host: normalizedHost,
                    username: trimmedUsername,
                    createdAt: now,
                    updatedAt: now,
                    lastUsedAt: nil,
                    containerID: containerID,
                    notes: effectiveNotes
                )

                try addKeychainItem(
                    metadata: metadata,
                    host: normalizedHost,
                    username: trimmedUsername,
                    password: password
                )
            }

            refresh()
        } catch {
            recordError(error)
            throw error
        }
    }

    func updateCredential(
        _ entry: SavedPasswordSummary,
        url: URL,
        username: String,
        password: String,
        notes: String? = nil,
        containerID: UUID?
    ) throws {
        guard let normalizedOrigin = Self.normalizedOrigin(from: url),
              let normalizedHost = Self.normalizedHost(from: url)
        else {
            throw PasswordManagerError.invalidCredentialOrigin
        }

        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveNotes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil

        do {
            let metadata = SavedPasswordMetadata(
                id: entry.id,
                origin: normalizedOrigin,
                host: normalizedHost,
                username: trimmedUsername,
                createdAt: entry.createdAt,
                updatedAt: nowProvider(),
                lastUsedAt: entry.lastUsedAt,
                containerID: containerID,
                notes: effectiveNotes
            )

            let attributes: [String: Any] = try [
                kSecAttrGeneric as String: encode(metadata: metadata),
                kSecAttrLabel as String: normalizedHost,
                kSecAttrComment as String: trimmedUsername,
                kSecValueData as String: Data(password.utf8)
            ]

            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecValuePersistentRef as String: entry.persistentReference
            ]

            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard status == errSecSuccess else {
                throw PasswordManagerError.keychainStatus(status)
            }

            refresh()
        } catch {
            recordError(error)
            throw error
        }
    }

    func importCredentials(
        _ records: [ImportedPasswordRecord],
        into containerID: UUID?
    ) throws -> PasswordImportResult {
        var added = 0
        var updated = 0
        var skipped = 0

        for record in records {
            guard !record.password.isEmpty,
                  let url = Self.normalizeWebURL(from: record.urlString),
                  let normalizedOrigin = Self.normalizedOrigin(from: url),
                  let normalizedHost = Self.normalizedHost(from: url)
            else {
                skipped += 1
                continue
            }

            let trimmedUsername = record.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let existing = scopedEntries(for: containerID, includeLegacyFallback: true).first {
                let originMatches = $0.origin == normalizedOrigin
                let legacyHostMatches = $0.origin == nil && Self.normalizeHost($0.host) == normalizedHost
                return (originMatches || legacyHostMatches) && $0.username == trimmedUsername
            }

            try upsertCredential(
                for: url,
                username: trimmedUsername,
                password: record.password,
                notes: record.notes,
                containerID: containerID
            )

            if existing != nil {
                updated += 1
            } else {
                added += 1
            }
        }

        return PasswordImportResult(addedCount: added, updatedCount: updated, skippedCount: skipped)
    }

    func exportCSV(for containerID: UUID?) throws -> String {
        let targetEntries = entries(for: containerID)
        var records: [ExportedPasswordRecord] = []
        records.reserveCapacity(targetEntries.count)

        for entry in targetEntries {
            let password = try revealPassword(for: entry)
            let url = entry.origin ?? "https://\(entry.host)"
            records.append(
                ExportedPasswordRecord(
                    name: entry.host,
                    url: url,
                    username: entry.username,
                    password: password,
                    note: entry.notes ?? ""
                )
            )
        }

        return PasswordCSVCodec.serialize(records)
    }

    func markUsed(_ entry: SavedPasswordSummary) {
        do {
            let metadata = SavedPasswordMetadata(
                id: entry.id,
                origin: entry.origin,
                host: entry.host,
                username: entry.username,
                createdAt: entry.createdAt,
                updatedAt: entry.updatedAt,
                lastUsedAt: nowProvider(),
                containerID: entry.containerID,
                notes: entry.notes
            )

            let attributes: [String: Any] = try [
                kSecAttrGeneric as String: encode(metadata: metadata)
            ]
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecValuePersistentRef as String: entry.persistentReference
            ]

            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard status == errSecSuccess else {
                throw PasswordManagerError.keychainStatus(status)
            }

            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func delete(_ entry: SavedPasswordSummary) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecValuePersistentRef as String: entry.persistentReference
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw PasswordManagerError.keychainStatus(status)
        }

        refresh()
    }

    func deleteEntries(for containerID: UUID) throws {
        let scopedEntries = entries(for: containerID)

        defer {
            refresh()
        }

        do {
            for entry in scopedEntries {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecValuePersistentRef as String: entry.persistentReference
                ]

                let status = SecItemDelete(query as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw PasswordManagerError.keychainStatus(status)
                }
            }
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
            throw error
        }
    }

    func generateStrongPassword() -> String {
        Self.generateStrongPassword()
    }

    static func generateStrongPassword() -> String {
        if #available(macOS 11.0, *),
           let generated = SecCreateSharedWebCredentialPassword() as String?
        {
            return generated
        }

        let uppercase = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let lowercase = Array("abcdefghijkmnopqrstuvwxyz")
        let digits = Array("3456789")
        let symbols = Array("!@#$%^&*")
        let allCharacters = uppercase + lowercase + digits + symbols

        var password = [
            uppercase.randomElement(),
            lowercase.randomElement(),
            digits.randomElement(),
            symbols.randomElement()
        ].compactMap { $0 }

        while password.count < 20 {
            if let character = allCharacters.randomElement() {
                password.append(character)
            }
        }

        return String(password.shuffled())
    }

    func authenticate(reason: String, forcePrompt: Bool = false) async -> Bool {
        if !forcePrompt, hasActiveUnlockSession {
            refreshUnlockSession()
            return true
        }

        let succeeded: Bool
        if let authenticationEvaluator {
            succeeded = await authenticationEvaluator(reason)
        } else {
            let context = LAContext()
            context.localizedCancelTitle = L10n.string("Cancel")

            var error: NSError?
            if !context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
                succeeded = true
            } else {
                succeeded = await withCheckedContinuation { continuation in
                    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                        continuation.resume(returning: success)
                    }
                }
            }
        }

        if succeeded {
            refreshUnlockSession()
        }
        return succeeded
    }

    private func refreshUnlockSession() {
        let nextUntil = nowProvider().addingTimeInterval(unlockSessionDuration)
        sessionLock.lock()
        sessionUnlockedUntil = nextUntil
        sessionLock.unlock()

        if Thread.isMainThread {
            isSessionUnlocked = true
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.isSessionUnlocked = true
            }
        }
    }

    func canUseBiometricAuthentication() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    func currentAccountDisplayName() -> String {
        NSFullUserName()
    }

    func copyToPasteboard(_ value: String) {
        copyToPasteboard(value, clearingAfter: nil)
    }

    func copySensitiveToPasteboard(_ value: String) {
        copyToPasteboard(value, clearingAfter: 90)
    }

    static func normalizeHost(_ host: String) -> String {
        host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    static func normalizedHost(from url: URL) -> String? {
        guard let host = url.host, !host.isEmpty else {
            return nil
        }
        return normalizeHost(host)
    }

    static func normalizedOrigin(from url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = normalizedHost(from: url)
        else {
            return nil
        }

        var components = URLComponents()
        components.scheme = scheme
        components.host = host

        if let port = url.port, port != defaultPort(for: scheme) {
            components.port = port
        }

        return components.url?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func normalizeWebURL(from rawInput: String) -> URL? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else {
            candidate = "https://\(trimmed)"
        }

        guard let url = URL(string: candidate),
              normalizedOrigin(from: url) != nil
        else {
            return nil
        }

        return url
    }

    static func registrableDomain(for host: String) -> String {
        let normalized = normalizeHost(host)
        guard !normalized.isEmpty else { return "" }
        if normalized == "localhost" || normalized.allSatisfy({ $0.isNumber || $0 == "." || $0 == ":" }) {
            return normalized
        }

        let labels = normalized.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return normalized }

        let multiPartSuffixes: Set<String> = [
            "co.uk", "org.uk", "ac.uk", "gov.uk",
            "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
            "com.hk", "com.tw", "com.au", "net.au", "org.au",
            "co.jp", "ne.jp", "or.jp", "co.kr", "com.br", "com.sg"
        ]

        let lastTwo = labels.suffix(2).joined(separator: ".")
        if labels.count >= 3, multiPartSuffixes.contains(lastTwo) {
            return labels.suffix(3).joined(separator: ".")
        }

        return lastTwo
    }

    static func looksLikeEmail(_ value: String) -> Bool {
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty,
              let atIndex = trimmedValue.firstIndex(of: "@")
        else {
            return false
        }

        let localPart = trimmedValue[..<atIndex]
        let domainStart = trimmedValue.index(after: atIndex)
        guard domainStart < trimmedValue.endIndex else {
            return false
        }

        let domainPart = trimmedValue[domainStart...]
        return !localPart.isEmpty
            && domainPart.contains(".")
            && !domainPart.hasPrefix(".")
            && !domainPart.hasSuffix(".")
    }

    private func loadEntries() throws -> [SavedPasswordSummary] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnAttributes as String: true,
            kSecReturnPersistentRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw PasswordManagerError.keychainStatus(status)
        }

        guard let records = result as? [[String: Any]] else {
            return []
        }

        let decodedEntries: [SavedPasswordSummary] = records.compactMap { record -> SavedPasswordSummary? in
            guard let persistentReference = record[kSecValuePersistentRef as String] as? Data else {
                return nil
            }

            if let genericData = record[kSecAttrGeneric as String] as? Data,
               let metadata = try? decoder.decode(SavedPasswordMetadata.self, from: genericData)
            {
                return SavedPasswordSummary(metadata: metadata, persistentReference: persistentReference)
            }

            guard let account = record[kSecAttrAccount as String] as? String,
                  let host = record[kSecAttrLabel as String] as? String
            else {
                return nil
            }

            let fallbackMetadata = SavedPasswordMetadata(
                id: account,
                origin: nil,
                host: host,
                username: record[kSecAttrComment as String] as? String ?? "",
                createdAt: Date.distantPast,
                updatedAt: Date.distantPast,
                lastUsedAt: nil,
                containerID: nil,
                notes: nil
            )
            return SavedPasswordSummary(metadata: fallbackMetadata, persistentReference: persistentReference)
        }

        var uniqueByID: [String: SavedPasswordSummary] = [:]
        for entry in decodedEntries {
            if let existing = uniqueByID[entry.id] {
                if entry.updatedAt > existing.updatedAt {
                    uniqueByID[entry.id] = entry
                }
            } else {
                uniqueByID[entry.id] = entry
            }
        }

        return uniqueByID.values.sorted {
            if $0.host != $1.host {
                return $0.host.localizedCaseInsensitiveCompare($1.host) == .orderedAscending
            }
            return $0.displayUsername.localizedCaseInsensitiveCompare($1.displayUsername) == .orderedAscending
        }
    }

    private func addKeychainItem(
        metadata: SavedPasswordMetadata,
        host: String,
        username: String,
        password: String
    ) throws {
        let baseItem: [String: Any] = try [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: metadata.id,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecAttrGeneric as String: encode(metadata: metadata),
            kSecAttrLabel as String: host,
            kSecAttrComment as String: username,
            kSecValueData as String: Data(password.utf8)
        ]

        #if !DEBUG
            var syncedItem = baseItem
            syncedItem[kSecAttrSynchronizable as String] = kCFBooleanTrue as Any
            let syncStatus = SecItemAdd(syncedItem as CFDictionary, nil)
            if syncStatus == errSecSuccess {
                setLocalFallbackFlag(false)
                return
            }

            let fallbackStatuses: Set<OSStatus> = [
                errSecMissingEntitlement,
                errSecParam,
                errSecNotAvailable,
                errSecUnimplemented,
                errSecInteractionNotAllowed
            ]
            guard fallbackStatuses.contains(syncStatus) else {
                throw PasswordManagerError.keychainStatus(syncStatus)
            }
        #endif

        let localStatus = SecItemAdd(baseItem as CFDictionary, nil)
        guard localStatus == errSecSuccess else {
            throw PasswordManagerError.keychainStatus(localStatus)
        }
        setLocalFallbackFlag(true)
    }

    private func setLocalFallbackFlag(_ usedFallback: Bool) {
        if Thread.isMainThread {
            lastKeychainUsedLocalFallback = usedFallback
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.lastKeychainUsedLocalFallback = usedFallback
            }
        }
    }

    private func recordError(_ error: Error) {
        let message = error.localizedDescription
        if Thread.isMainThread {
            lastErrorMessage = message
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.lastErrorMessage = message
            }
        }
    }

    private func encode(metadata: SavedPasswordMetadata) throws -> Data {
        try encoder.encode(metadata)
    }

    private func scopedEntries(for containerID: UUID?, includeLegacyFallback: Bool = false) -> [SavedPasswordSummary] {
        loadLock.lock()
        let snapshot = cachedEntries
        loadLock.unlock()

        guard let containerID else {
            return snapshot
        }

        return snapshot.filter { entry in
            if entry.containerID == containerID {
                return true
            }

            return includeLegacyFallback && entry.containerID == nil
        }
    }

    private func migrateLegacyEntriesIfNeeded(_ loadedEntries: [SavedPasswordSummary]) throws -> Bool {
        let legacyEntries = loadedEntries.filter { $0.containerID == nil }
        guard !legacyEntries.isEmpty,
              let destinationContainerID = legacyMigrationContainerID()
        else {
            return false
        }

        for entry in legacyEntries {
            let metadata = SavedPasswordMetadata(
                id: entry.id,
                origin: entry.origin,
                host: entry.host,
                username: entry.username,
                createdAt: entry.createdAt,
                updatedAt: entry.updatedAt,
                lastUsedAt: entry.lastUsedAt,
                containerID: destinationContainerID
            )

            let attributes: [String: Any] = try [
                kSecAttrGeneric as String: encode(metadata: metadata)
            ]
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecValuePersistentRef as String: entry.persistentReference
            ]

            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard status == errSecSuccess else {
                throw PasswordManagerError.keychainStatus(status)
            }
        }

        return true
    }

    private func legacyMigrationContainerID() -> UUID? {
        guard let modelContainer = try? ModelConfiguration.createLinoContainer(isPrivate: false) else {
            return nil
        }

        let context = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<TabContainer>(
            sortBy: [SortDescriptor(\TabContainer.createdAt, order: .forward)]
        )

        return try? context.fetch(descriptor).first?.id
    }

    private func copyToPasteboard(_ value: String, clearingAfter timeout: TimeInterval?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)

        guard let timeout else {
            return
        }

        let expectedChangeCount = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            let currentPasteboard = NSPasteboard.general
            guard currentPasteboard.changeCount == expectedChangeCount,
                  currentPasteboard.string(forType: .string) == value
            else {
                return
            }

            currentPasteboard.clearContents()
        }
    }

    private static func isSecureDefaultPort(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else {
            return false
        }

        return url.port == nil || url.port == defaultPort(for: "https")
    }

    private static func defaultPort(for scheme: String) -> Int {
        switch scheme {
        case "http":
            return 80
        case "https":
            return 443
        default:
            return -1
        }
    }
}

enum PasswordManagerError: LocalizedError {
    case invalidStoredPassword
    case invalidCredentialOrigin
    case keychainStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidStoredPassword:
            return "Lino couldn't decode the stored password."
        case .invalidCredentialOrigin:
            return "Lino can only save passwords for web origins."
        case let .keychainStatus(status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return message
            }
            return "Keychain error \(status)."
        }
    }
}
