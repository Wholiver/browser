import AppKit
import Foundation

@MainActor
final class ExtensionManagerService: ObservableObject {
    static let shared = ExtensionManagerService()
    static let builtInUBOLID = "vellum.builtin.ubol"
    static var isRelaunching: Bool = false

    @Published private(set) var extensions: [BrowserExtension] = []
    @Published private(set) var requiresRestartToApply: Bool = false

    private let storageDirectory: URL
    private let registryURL: URL
    private let builtInUBOLPathOverride: String?
    private var startupSnapshotPaths: [String] = []

    init(storageDirectory: URL? = nil, builtInUBOLPathOverride: String? = nil) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
            self.storageDirectory = appSupport
                .appendingPathComponent("Vellum", isDirectory: true)
                .appendingPathComponent("Extensions", isDirectory: true)
        }
        self.registryURL = self.storageDirectory.appendingPathComponent("registry.json")
        self.builtInUBOLPathOverride = builtInUBOLPathOverride

        try? FileManager.default.createDirectory(at: self.storageDirectory, withIntermediateDirectories: true)
        reloadRegistry()
        startupSnapshotPaths = computeEnabledPaths()
    }

    var builtInUBOL: BrowserExtension? {
        extensions.first { $0.id == Self.builtInUBOLID }
    }

    var userExtensions: [BrowserExtension] {
        extensions.filter { !$0.isBuiltIn }
    }

    func activeStartupExtensionPaths() -> [String] {
        let paths = computeEnabledPaths()
        startupSnapshotPaths = paths
        requiresRestartToApply = false
        return paths
    }

    func reloadRegistry() {
        let persisted = loadPersistedExtensions()
        var loaded = persisted.filter { !$0.isBuiltIn }
        loaded = loaded.filter { ext in
            FileManager.default.fileExists(atPath: (ext.path as NSString).appendingPathComponent("manifest.json"))
        }

        let persistedUBOLEnabled = persisted
            .first(where: { $0.id == Self.builtInUBOLID })?
            .isEnabled ?? true

        if let ubolPath = resolveBuiltInUBOLPath(),
           let parsed = try? Self.parseManifest(inDirectory: URL(fileURLWithPath: ubolPath))
        {
            let ubol = BrowserExtension(
                id: Self.builtInUBOLID,
                name: parsed.name.isEmpty ? "uBlock Origin Lite" : parsed.name,
                version: parsed.version,
                summary: parsed.description.isEmpty ? "Built-in Manifest V3 content blocker." : parsed.description,
                path: ubolPath,
                isBuiltIn: true,
                isEnabled: persistedUBOLEnabled,
                manifestVersion: parsed.manifestVersion,
                installedAt: Date(timeIntervalSince1970: 0)
            )
            loaded.insert(ubol, at: 0)
        }

        extensions = loaded
        if loaded != persisted {
            savePersistedExtensions(loaded)
        }
    }

    func setEnabled(_ enabled: Bool, for id: String) {
        guard let idx = extensions.firstIndex(where: { $0.id == id }) else { return }
        guard extensions[idx].isEnabled != enabled else { return }
        extensions[idx].isEnabled = enabled
        savePersistedExtensions(extensions)
        updateRestartRequiredFlag()
    }

    func setBuiltInAdBlockerEnabled(_ enabled: Bool) {
        setEnabled(enabled, for: Self.builtInUBOLID)
    }

    @discardableResult
    func installUnpackedExtension(from sourceDirectory: URL) throws -> BrowserExtension {
        let parsed = try Self.parseManifest(inDirectory: sourceDirectory)
        let extID = "user-\(UUID().uuidString.lowercased())"
        let destDir = storageDirectory.appendingPathComponent(extID, isDirectory: true)
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destDir.path) {
            try FileManager.default.removeItem(at: destDir)
        }
        try FileManager.default.copyItem(at: sourceDirectory, to: destDir)

        let ext = BrowserExtension(
            id: extID,
            name: parsed.name,
            version: parsed.version,
            summary: parsed.description,
            path: destDir.path,
            isBuiltIn: false,
            isEnabled: true,
            manifestVersion: parsed.manifestVersion,
            installedAt: Date()
        )
        extensions.append(ext)
        savePersistedExtensions(extensions)
        updateRestartRequiredFlag()
        return ext
    }

    @discardableResult
    func installCRXExtension(from crxFileURL: URL) throws -> BrowserExtension {
        let data = try Data(contentsOf: crxFileURL)
        let zipOffset = try Self.zipPayloadOffset(inCRXData: data)
        let zipData = data.subdata(in: zipOffset ..< data.count)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vellum-crx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let tmpZip = tmpDir.appendingPathComponent("payload.zip")
        try zipData.write(to: tmpZip, options: .atomic)

        let unpackedDir = tmpDir.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: unpackedDir, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-xk", tmpZip.path, unpackedDir.path]
        let errPipe = Pipe()
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "ditto failed"
            throw BrowserExtensionError.extractionFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        return try installUnpackedExtension(from: unpackedDir)
    }

    func removeExtension(id: String) {
        guard let idx = extensions.firstIndex(where: { $0.id == id }),
              !extensions[idx].isBuiltIn
        else {
            return
        }
        let ext = extensions.remove(at: idx)
        if ext.path.hasPrefix(storageDirectory.path) {
            try? FileManager.default.removeItem(atPath: ext.path)
        }
        savePersistedExtensions(extensions)
        updateRestartRequiredFlag()
    }

    func relaunchApplication() {
        Self.isRelaunching = true
        let bundlePath = Bundle.main.bundleURL.path
        let pid = ProcessInfo.processInfo.processIdentifier
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c",
            "pid=\"$1\"; app=\"$2\"; i=0; while kill -0 \"$pid\" 2>/dev/null && [ \"$i\" -lt 150 ]; do sleep 0.1; i=$((i+1)); done; if ! kill -0 \"$pid\" 2>/dev/null; then /usr/bin/open -a \"$app\"; fi",
            "_",
            "\(pid)",
            bundlePath
        ]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
        NSApp.terminate(nil)
    }

    // MARK: - Manifest & CRX Parsing (Testable)

    struct ParsedManifest: Equatable {
        let name: String
        let version: String
        let description: String
        let manifestVersion: Int
    }

    static func parseManifest(inDirectory directoryURL: URL) throws -> ParsedManifest {
        let manifestURL = directoryURL.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw BrowserExtensionError.missingManifest
        }
        guard let data = try? Data(contentsOf: manifestURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw BrowserExtensionError.invalidManifest
        }

        let rawName = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = resolveLocalizedPlaceholder(rawName, in: directoryURL)
            ?? (rawName.isEmpty ? directoryURL.lastPathComponent : rawName)
        let rawDesc = (json["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedDesc = resolveLocalizedPlaceholder(rawDesc, in: directoryURL) ?? rawDesc
        let version = (json["version"] as? String) ?? "1.0.0"
        let manifestVersion = (json["manifest_version"] as? Int) ?? 3

        return ParsedManifest(
            name: resolvedName,
            version: version,
            description: resolvedDesc,
            manifestVersion: manifestVersion
        )
    }

    /// Resolves Chrome `__MSG_key__` i18n tokens from `_locales/en/messages.json` if present.
    private static func resolveLocalizedPlaceholder(_ raw: String, in directoryURL: URL) -> String? {
        guard raw.hasPrefix("__MSG_"), raw.hasSuffix("__") else { return nil }
        let start = raw.index(raw.startIndex, offsetBy: 6)
        let end = raw.index(raw.endIndex, offsetBy: -2)
        let key = String(raw[start..<end])
        let messagesURL = directoryURL
            .appendingPathComponent("_locales", isDirectory: true)
            .appendingPathComponent("en", isDirectory: true)
            .appendingPathComponent("messages.json")
        guard let data = try? Data(contentsOf: messagesURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        if let entry = dict[key] as? [String: Any], let msg = entry["message"] as? String {
            return msg
        }
        // Case-insensitive lookup per Chrome extension i18n spec
        for (k, v) in dict where k.caseInsensitiveCompare(key) == .orderedSame {
            if let entry = v as? [String: Any], let msg = entry["message"] as? String {
                return msg
            }
        }
        return nil
    }

    /// Parses CRX2 and CRX3 binary headers and returns the byte offset of the embedded ZIP payload.
    static func zipPayloadOffset(inCRXData data: Data) throws -> Int {
        guard data.count >= 12 else {
            throw BrowserExtensionError.invalidCRXHeader
        }
        // Magic: "Cr24" (0x43, 0x72, 0x32, 0x34)
        let magic = data.prefix(4)
        guard magic == Data([0x43, 0x72, 0x32, 0x34]) else {
            throw BrowserExtensionError.invalidCRXHeader
        }

        let version = readUInt32LE(data, at: 4)
        switch version {
        case 2:
            guard data.count >= 16 else { throw BrowserExtensionError.invalidCRXHeader }
            let pubKeyLen = Int(readUInt32LE(data, at: 8))
            let sigLen = Int(readUInt32LE(data, at: 12))
            let offset = 16 + pubKeyLen + sigLen
            guard offset < data.count else { throw BrowserExtensionError.invalidCRXHeader }
            return offset
        case 3:
            let headerSize = Int(readUInt32LE(data, at: 8))
            let offset = 12 + headerSize
            guard offset < data.count else { throw BrowserExtensionError.invalidCRXHeader }
            return offset
        default:
            throw BrowserExtensionError.invalidCRXHeader
        }
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset])
        let b1 = UInt32(data[data.startIndex + offset + 1]) << 8
        let b2 = UInt32(data[data.startIndex + offset + 2]) << 16
        let b3 = UInt32(data[data.startIndex + offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    // MARK: - Internal Helpers

    private func resolveBuiltInUBOLPath() -> String? {
        if let override = builtInUBOLPathOverride,
           FileManager.default.fileExists(atPath: (override as NSString).appendingPathComponent("manifest.json"))
        {
            return override
        }
        if let resURL = Bundle.main.resourceURL {
            let bundled = resURL.appendingPathComponent("Extensions/ubol", isDirectory: true)
            if FileManager.default.fileExists(atPath: bundled.appendingPathComponent("manifest.json").path) {
                return bundled.path
            }
        }
        return nil
    }

    private func computeEnabledPaths() -> [String] {
        extensions.filter(\.isEnabled).map(\.path)
    }

    private func updateRestartRequiredFlag() {
        requiresRestartToApply = computeEnabledPaths() != startupSnapshotPaths
    }

    private func loadPersistedExtensions() -> [BrowserExtension] {
        guard let data = try? Data(contentsOf: registryURL),
              let decoded = try? JSONDecoder().decode([BrowserExtension].self, from: data)
        else {
            return []
        }
        return decoded
    }

    private func savePersistedExtensions(_ items: [BrowserExtension]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: registryURL, options: .atomic)
    }
}
