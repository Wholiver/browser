import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
import Security

struct StoredPasskeySummary: Identifiable, Codable, Equatable, Hashable {
    var id: String { credentialIDBase64URL }
    let credentialIDBase64URL: String
    let rpID: String
    let rpName: String?
    let userIDBase64URL: String
    let userName: String
    let userDisplayName: String?
    var signCount: UInt32
    let createdAt: Date
    var lastUsedAt: Date?
    let containerID: UUID?

    var displayAccount: String {
        if let display = userDisplayName, !display.isEmpty, display != userName {
            return "\(display) (\(userName))"
        }
        return userName.isEmpty ? "Passkey" : userName
    }
}

/// Minimal deterministic CBOR encoder (RFC 8949) for WebAuthn COSE EC2 P-256 keys & attestationObject.
enum WebAuthnCBOREncoder {
    static func encodeUnsigned(_ value: UInt64) -> Data {
        encodeHead(majorType: 0, value: value)
    }

    static func encodeNegative(_ value: Int64) -> Data {
        precondition(value < 0)
        return encodeHead(majorType: 1, value: UInt64(-1 - value))
    }

    static func encodeInt(_ value: Int64) -> Data {
        value >= 0 ? encodeUnsigned(UInt64(value)) : encodeNegative(value)
    }

    static func encodeBytes(_ data: Data) -> Data {
        var out = encodeHead(majorType: 2, value: UInt64(data.count))
        out.append(data)
        return out
    }

    static func encodeText(_ text: String) -> Data {
        let utf8 = Data(text.utf8)
        var out = encodeHead(majorType: 3, value: UInt64(utf8.count))
        out.append(utf8)
        return out
    }

    static func encodeMap(_ entries: [(Data, Data)]) -> Data {
        var out = encodeHead(majorType: 5, value: UInt64(entries.count))
        for (k, v) in entries {
            out.append(k)
            out.append(v)
        }
        return out
    }

    /// Encodes a P-256 public key as a COSE_Key (kty=EC2(2), alg=ES256(-7), crv=P-256(1), x, y).
    static func encodeCOSEP256PublicKey(x: Data, y: Data) -> Data {
        encodeMap([
            (encodeInt(1), encodeInt(2)),
            (encodeInt(3), encodeInt(-7)),
            (encodeInt(-1), encodeInt(1)),
            (encodeInt(-2), encodeBytes(x)),
            (encodeInt(-3), encodeBytes(y))
        ])
    }

    /// Encodes a WebAuthn `"none"` attestationObject.
    static func encodeNoneAttestationObject(authData: Data) -> Data {
        encodeMap([
            (encodeText("fmt"), encodeText("none")),
            (encodeText("attStmt"), encodeMap([])),
            (encodeText("authData"), encodeBytes(authData))
        ])
    }

    private static func encodeHead(majorType: UInt8, value: UInt64) -> Data {
        let major = majorType << 5
        var out = Data()
        if value < 24 {
            out.append(major | UInt8(value))
        } else if value <= UInt64(UInt8.max) {
            out.append(major | 24)
            out.append(UInt8(value))
        } else if value <= UInt64(UInt16.max) {
            out.append(major | 25)
            var be = UInt16(value).bigEndian
            out.append(Data(bytes: &be, count: 2))
        } else if value <= UInt64(UInt32.max) {
            out.append(major | 26)
            var be = UInt32(value).bigEndian
            out.append(Data(bytes: &be, count: 4))
        } else {
            out.append(major | 27)
            var be = value.bigEndian
            out.append(Data(bytes: &be, count: 8))
        }
        return out
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}

/// Vellum's built-in local Touch ID Passkey (WebAuthn Platform Authenticator) for unsigned / ad-hoc builds.
/// Uses macOS `LAContext` biometrics + `CryptoKit` P-256 keys stored in Vellum's local Keychain,
/// seamlessly coexisting with CEF's native USB security keys and QR hybrid passkeys.
@MainActor
final class VellumPasskeyAuthenticator: ObservableObject {
    static let shared = VellumPasskeyAuthenticator()

    @Published private(set) var passkeys: [StoredPasskeySummary] = []

    private let keychainService = "com.vellumbrowser.app.passkeys"
    private let metadataURL: URL

    init(metadataURL: URL? = nil) {
        if let metadataURL {
            self.metadataURL = metadataURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
            let dir = appSupport.appendingPathComponent("Vellum", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.metadataURL = dir.appendingPathComponent("passkeys-metadata.json")
        }
        self.passkeys = loadMetadataFromDisk()
    }

    var isTouchIDAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
            || context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    func passkeys(for containerID: UUID?) -> [StoredPasskeySummary] {
        guard let containerID else { return passkeys }
        return passkeys.filter { $0.containerID == nil || $0.containerID == containerID }
    }

    func refresh() {
        passkeys = loadMetadataFromDisk()
    }

    func deletePasskey(_ summary: StoredPasskeySummary) {
        deletePrivateKeyFromKeychain(credentialID: summary.credentialIDBase64URL)
        passkeys.removeAll { $0.credentialIDBase64URL == summary.credentialIDBase64URL }
        saveMetadataToDisk(passkeys)
    }

    func deletePasskeys(for spaceID: UUID) {
        let matching = passkeys.filter { $0.containerID == spaceID }
        guard !matching.isEmpty else { return }
        for summary in matching {
            deletePrivateKeyFromKeychain(credentialID: summary.credentialIDBase64URL)
        }
        passkeys.removeAll { $0.containerID == spaceID }
        saveMetadataToDisk(passkeys)
    }

    // MARK: - Origin & RP ID Validation

    private static let disallowedPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
        "com.au", "net.au", "org.au", "gov.au",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp",
        "co.kr", "or.kr", "com.hk", "com.tw", "com.sg",
        "com.br", "co.in", "co.nz", "co.za",
        "github.io", "gitlab.io", "pages.dev", "workers.dev",
        "vercel.app", "netlify.app", "appspot.com", "herokuapp.com",
        "amazonaws.com", "cloudfront.net", "azurewebsites.net",
        "firebaseapp.com", "web.app", "fly.dev"
    ]

    static func authoritativeSecureOrigin(from pageURL: URL?) -> (origin: String, host: String)? {
        guard let pageURL,
              let scheme = pageURL.scheme?.lowercased(),
              let rawHost = pageURL.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty
        else {
            return nil
        }

        let normalizedHost = rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
            ? String(rawHost.dropFirst().dropLast())
            : rawHost

        let isLoopbackHost = normalizedHost == "localhost"
            || normalizedHost == "127.0.0.1"
            || normalizedHost == "::1"

        guard scheme == "https" || (scheme == "http" && isLoopbackHost) else {
            return nil
        }

        let formattedHost = normalizedHost.contains(":") ? "[\(normalizedHost)]" : normalizedHost
        let defaultPort = (scheme == "https") ? 443 : 80
        if let port = pageURL.port, port != defaultPort {
            return ("\(scheme)://\(formattedHost):\(port)", normalizedHost)
        }
        return ("\(scheme)://\(formattedHost)", normalizedHost)
    }

    static func isValidRPID(_ rpID: String, forPageHost host: String) -> Bool {
        let normalizedRP = rpID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedRP.isEmpty, !normalizedHost.isEmpty else { return false }
        guard !normalizedRP.hasPrefix("."), !normalizedRP.hasSuffix("."), !normalizedRP.contains("..") else {
            return false
        }

        let isLoopbackRP = normalizedRP == "localhost" || normalizedRP == "::1"
        if !normalizedRP.contains("."), !isLoopbackRP {
            return false
        }
        if disallowedPublicSuffixes.contains(normalizedRP) {
            return false
        }

        if normalizedRP == normalizedHost { return true }
        return normalizedHost.hasSuffix(".\(normalizedRP)") && normalizedRP.contains(".")
    }

    // MARK: - Bridge Dispatcher

    func handleBridgeRequest(
        _ payload: [String: Any],
        pageURL: URL?,
        spaceID: UUID
    ) async -> [String: Any] {
        guard let action = payload["action"] as? String else {
            return ["error": "InvalidStateError", "message": "Missing action"]
        }

        switch action {
        case "isAvailable":
            return ["ok": true, "available": isTouchIDAvailable]
        case "create":
            return await handleCreate(payload, pageURL: pageURL, spaceID: spaceID)
        case "get":
            return await handleGet(payload, pageURL: pageURL, spaceID: spaceID)
        default:
            return ["fallback": true]
        }
    }

    // MARK: - Registration (navigator.credentials.create)

    private func handleCreate(
        _ payload: [String: Any],
        pageURL: URL?,
        spaceID: UUID
    ) async -> [String: Any] {
        guard isTouchIDAvailable,
              let challengeB64 = payload["challenge"] as? String
        else {
            return ["fallback": true]
        }

        guard let (origin, pageHost) = Self.authoritativeSecureOrigin(from: pageURL) else {
            return ["error": "SecurityError", "message": "Passkeys require a secure origin."]
        }

        let rpID = ((payload["rpId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0.lowercased()
        } ?? pageHost.lowercased()

        guard Self.isValidRPID(rpID, forPageHost: pageHost) else {
            return ["error": "SecurityError", "message": "Invalid RP ID for origin"]
        }

        let rpName = payload["rpName"] as? String
        let userName = (payload["userName"] as? String) ?? ""
        let userDisplayName = payload["userDisplayName"] as? String
        let userIDB64 = (payload["userId"] as? String) ?? Base64URL.encode(Data(UUID().uuidString.utf8))

        let excludeIDs = Set(payload["excludeCredentialIds"] as? [String] ?? [])
        if !excludeIDs.isEmpty, passkeys.contains(where: { entry in
            entry.rpID == rpID
                && (entry.containerID == nil || entry.containerID == spaceID)
                && excludeIDs.contains(entry.credentialIDBase64URL)
        }) {
            return ["error": "InvalidStateError", "message": "A matching passkey already exists on this device."]
        }

        let choice = promptCreateChoice(rpID: rpID, userName: userName)
        switch choice {
        case .useNativeFallback:
            return ["fallback": true]
        case .cancel:
            return ["error": "NotAllowedError", "message": "Passkey creation cancelled by user."]
        case .useVellumTouchID:
            break
        }

        let authReason = "Create a passkey for \(rpID)"
        let authenticated = await authenticateWithTouchID(reason: authReason)
        guard authenticated else {
            return ["error": "NotAllowedError", "message": "Touch ID authentication failed or cancelled."]
        }

        do {
            let result = try createCredential(
                rpID: rpID,
                rpName: rpName,
                origin: origin,
                challengeBase64URL: challengeB64,
                userIDBase64URL: userIDB64,
                userName: userName,
                userDisplayName: userDisplayName,
                spaceID: spaceID
            )
            return result
        } catch {
            return ["error": "UnknownError", "message": error.localizedDescription]
        }
    }

    func createCredential(
        rpID: String,
        rpName: String?,
        origin: String,
        challengeBase64URL: String,
        userIDBase64URL: String,
        userName: String,
        userDisplayName: String?,
        spaceID: UUID?
    ) throws -> [String: Any] {
        let privateKey = P256.Signing.PrivateKey()
        var randomBytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        let credIDData = status == errSecSuccess ? Data(randomBytes) : Data(SHA256.hash(data: privateKey.publicKey.rawRepresentation))
        let credIDB64 = Base64URL.encode(credIDData)

        let rawPub = privateKey.publicKey.rawRepresentation
        let xCoord = rawPub.prefix(32)
        let yCoord = rawPub.suffix(32)
        let coseKey = WebAuthnCBOREncoder.encodeCOSEP256PublicKey(x: Data(xCoord), y: Data(yCoord))

        let rpIDHash = Data(SHA256.hash(data: Data(rpID.utf8)))
        let flags: UInt8 = 0x5D
        var signCountBE = UInt32(0).bigEndian
        let aaguid = Data(repeating: 0, count: 16)
        var credLenBE = UInt16(credIDData.count).bigEndian

        var authData = Data()
        authData.append(rpIDHash)
        authData.append(flags)
        authData.append(Data(bytes: &signCountBE, count: 4))
        authData.append(aaguid)
        authData.append(Data(bytes: &credLenBE, count: 2))
        authData.append(credIDData)
        authData.append(coseKey)

        let attestationObject = WebAuthnCBOREncoder.encodeNoneAttestationObject(authData: authData)
        let clientDataJSON = try Self.encodeClientDataJSON(
            type: "webauthn.create",
            challenge: challengeBase64URL,
            origin: origin
        )
        let spkiData = privateKey.publicKey.derRepresentation

        try savePrivateKeyToKeychain(privateKey.rawRepresentation, credentialID: credIDB64)

        let summary = StoredPasskeySummary(
            credentialIDBase64URL: credIDB64,
            rpID: rpID,
            rpName: rpName,
            userIDBase64URL: userIDBase64URL,
            userName: userName,
            userDisplayName: userDisplayName,
            signCount: 0,
            createdAt: Date(),
            lastUsedAt: Date(),
            containerID: spaceID
        )
        let replacedPasskeys = passkeys.filter {
            $0.rpID == rpID && $0.userIDBase64URL == userIDBase64URL && $0.containerID == spaceID
        }
        for replaced in replacedPasskeys {
            deletePrivateKeyFromKeychain(credentialID: replaced.credentialIDBase64URL)
        }
        passkeys.removeAll { $0.rpID == rpID && $0.userIDBase64URL == userIDBase64URL && $0.containerID == spaceID }
        passkeys.insert(summary, at: 0)
        saveMetadataToDisk(passkeys)

        return [
            "ok": true,
            "id": credIDB64,
            "rawId": credIDB64,
            "clientDataJSON": Base64URL.encode(clientDataJSON),
            "attestationObject": Base64URL.encode(attestationObject),
            "authenticatorData": Base64URL.encode(authData),
            "publicKey": Base64URL.encode(spkiData),
            "publicKeyAlgorithm": -7,
            "transports": ["internal"]
        ]
    }

    // MARK: - Assertion (navigator.credentials.get)

    private func handleGet(
        _ payload: [String: Any],
        pageURL: URL?,
        spaceID: UUID
    ) async -> [String: Any] {
        guard isTouchIDAvailable,
              let challengeB64 = payload["challenge"] as? String
        else {
            return ["fallback": true]
        }

        guard let (origin, pageHost) = Self.authoritativeSecureOrigin(from: pageURL) else {
            return ["error": "SecurityError", "message": "Passkeys require a secure origin."]
        }

        let rpID = ((payload["rpId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0.lowercased()
        } ?? pageHost.lowercased()

        guard Self.isValidRPID(rpID, forPageHost: pageHost) else {
            return ["error": "SecurityError", "message": "Invalid RP ID for origin"]
        }

        let allowIDs = Set(payload["allowCredentialIds"] as? [String] ?? [])
        let candidates = passkeys.filter { entry in
            guard entry.rpID == rpID else { return false }
            if let entryContainer = entry.containerID, entryContainer != spaceID {
                return false
            }
            if !allowIDs.isEmpty {
                return allowIDs.contains(entry.credentialIDBase64URL)
            }
            return true
        }

        guard !candidates.isEmpty else {
            return ["fallback": true]
        }

        let selection = promptAssertionChoice(rpID: rpID, candidates: candidates)
        let chosen: StoredPasskeySummary
        switch selection {
        case .useNativeFallback:
            return ["fallback": true]
        case .cancel:
            return ["error": "NotAllowedError", "message": "Passkey sign-in cancelled by user."]
        case .selected(let candidate):
            chosen = candidate
        }

        let authReason = "Sign in to \(rpID) as \(chosen.displayAccount)"
        let authenticated = await authenticateWithTouchID(reason: authReason)
        guard authenticated else {
            return ["error": "NotAllowedError", "message": "Touch ID authentication failed or cancelled."]
        }

        do {
            return try signAssertion(
                for: chosen,
                origin: origin,
                challengeBase64URL: challengeB64
            )
        } catch {
            return ["error": "UnknownError", "message": error.localizedDescription]
        }
    }

    func signAssertion(
        for summary: StoredPasskeySummary,
        origin: String,
        challengeBase64URL: String
    ) throws -> [String: Any] {
        let keyData = try loadPrivateKeyFromKeychain(credentialID: summary.credentialIDBase64URL)
        let privateKey = try P256.Signing.PrivateKey(rawRepresentation: keyData)

        let nextSignCount = summary.signCount &+ 1
        let rpIDHash = Data(SHA256.hash(data: Data(summary.rpID.utf8)))
        let flags: UInt8 = 0x1D
        var signCountBE = nextSignCount.bigEndian

        var authData = Data()
        authData.append(rpIDHash)
        authData.append(flags)
        authData.append(Data(bytes: &signCountBE, count: 4))

        let clientDataJSON = try Self.encodeClientDataJSON(
            type: "webauthn.get",
            challenge: challengeBase64URL,
            origin: origin
        )
        let clientDataHash = Data(SHA256.hash(data: clientDataJSON))

        var signedPayload = Data()
        signedPayload.append(authData)
        signedPayload.append(clientDataHash)

        let signatureDER = try privateKey.signature(for: signedPayload).derRepresentation

        if let idx = passkeys.firstIndex(where: { $0.credentialIDBase64URL == summary.credentialIDBase64URL }) {
            passkeys[idx].signCount = nextSignCount
            passkeys[idx].lastUsedAt = Date()
            saveMetadataToDisk(passkeys)
        }

        return [
            "ok": true,
            "id": summary.credentialIDBase64URL,
            "rawId": summary.credentialIDBase64URL,
            "clientDataJSON": Base64URL.encode(clientDataJSON),
            "authenticatorData": Base64URL.encode(authData),
            "signature": Base64URL.encode(signatureDER),
            "userHandle": summary.userIDBase64URL
        ]
    }

    private static func encodeClientDataJSON(type: String, challenge: String, origin: String) throws -> Data {
        let obj: [String: Any] = [
            "type": type,
            "challenge": challenge,
            "origin": origin,
            "crossOrigin": false
        ]
        return try JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
    }

    // MARK: - Native UI Prompts & Biometrics

    private enum CreateChoice {
        case useVellumTouchID
        case useNativeFallback
        case cancel
    }

    private enum AssertionChoice {
        case selected(StoredPasskeySummary)
        case useNativeFallback
        case cancel
    }

    private func promptCreateChoice(rpID: String, userName: String) -> CreateChoice {
        let alert = NSAlert()
        alert.messageText = L10n.format("Create Passkey for %@", rpID)
        let accountLine = userName.isEmpty ? "" : "\(userName)\n\n"
        alert.informativeText = "\(accountLine)\(L10n.string("Save a local Touch ID passkey in Vellum, or continue with a phone QR code or USB security key."))"
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("Use Touch ID (Vellum)"))
        alert.addButton(withTitle: L10n.string("Phone QR / Security Key"))
        alert.addButton(withTitle: L10n.string("Cancel"))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .useVellumTouchID
        case .alertSecondButtonReturn:
            return .useNativeFallback
        default:
            return .cancel
        }
    }

    private func promptAssertionChoice(rpID: String, candidates: [StoredPasskeySummary]) -> AssertionChoice {
        let alert = NSAlert()
        alert.messageText = L10n.format("Sign in to %@ with Passkey", rpID)
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("Use Touch ID"))
        alert.addButton(withTitle: L10n.string("Phone QR / Security Key"))
        alert.addButton(withTitle: L10n.string("Cancel"))

        var popup: NSPopUpButton?
        if candidates.count > 1 {
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
            for candidate in candidates {
                picker.addItem(withTitle: candidate.displayAccount)
            }
            alert.accessoryView = picker
            alert.informativeText = L10n.string("Choose a Vellum Touch ID passkey or use a phone QR code / USB security key.")
            popup = picker
        } else {
            alert.informativeText = L10n.format(
                "Sign in as %@ with Touch ID, or use another device.",
                candidates[0].displayAccount
            )
        }

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let idx = popup?.indexOfSelectedItem ?? 0
            let safeIdx = max(0, min(idx, candidates.count - 1))
            return .selected(candidates[safeIdx])
        case .alertSecondButtonReturn:
            return .useNativeFallback
        default:
            return .cancel
        }
    }

    private func authenticateWithTouchID(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
            ? .deviceOwnerAuthenticationWithBiometrics
            : .deviceOwnerAuthentication
        do {
            return try await context.evaluatePolicy(policy, localizedReason: reason)
        } catch {
            return false
        }
    }

    // MARK: - Keychain & Disk Persistence

    private func savePrivateKeyToKeychain(_ keyData: Data, credentialID: String) throws {
        deletePrivateKeyFromKeychain(credentialID: credentialID)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: credentialID,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Failed to store passkey in Keychain (OSStatus \(status))."
            ])
        }
    }

    private func loadPrivateKeyFromKeychain(credentialID: String) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: credentialID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Passkey private key not found in Keychain (OSStatus \(status))."
            ])
        }
        return data
    }

    private func deletePrivateKeyFromKeychain(credentialID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: credentialID
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func loadMetadataFromDisk() -> [StoredPasskeySummary] {
        guard let data = try? Data(contentsOf: metadataURL),
              let decoded = try? JSONDecoder().decode([StoredPasskeySummary].self, from: data)
        else {
            return []
        }
        return decoded
    }

    private func saveMetadataToDisk(_ items: [StoredPasskeySummary]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: metadataURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadataURL.path)
    }
}
