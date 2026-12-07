import Foundation

struct BrowserExtension: Identifiable, Codable, Equatable, Hashable {
    let id: String
    var name: String
    var version: String
    var summary: String
    var path: String
    var isBuiltIn: Bool
    var isEnabled: Bool
    var manifestVersion: Int
    var installedAt: Date
}

enum BrowserExtensionError: LocalizedError, Equatable {
    case missingManifest
    case invalidManifest
    case invalidCRXHeader
    case extractionFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingManifest:
            return L10n.string("The selected folder does not contain a manifest.json file.")
        case .invalidManifest:
            return L10n.string("The extension manifest.json could not be parsed.")
        case .invalidCRXHeader:
            return L10n.string("The selected file is not a valid CRX2 or CRX3 Chrome extension package.")
        case .extractionFailed(let detail):
            return L10n.format("Failed to unpack extension: %@", detail)
        }
    }
}
