import Foundation

enum AgentErrorCode: String, Codable, Sendable {
    case spaceRequired = "SPACE_REQUIRED"
    case spaceNotFound = "SPACE_NOT_FOUND"
    case tabNotFound = "TAB_NOT_FOUND"
    case refStale = "REF_STALE"
    case invalidParams = "INVALID_PARAMS"
    case timeout = "TIMEOUT"
    case unauthorized = "UNAUTHORIZED"
    case hostUnavailable = "HOST_UNAVAILABLE"
    case executionFailed = "EXECUTION_FAILED"
}

struct AgentError: Error, Sendable {
    let code: AgentErrorCode
    let message: String
    let spaces: [AgentSpaceSummary]?

    init(code: AgentErrorCode, message: String, spaces: [AgentSpaceSummary]? = nil) {
        self.code = code
        self.message = message
        self.spaces = spaces
    }

    func toPayload() -> [String: Any] {
        var dict: [String: Any] = [
            "ok": false,
            "code": code.rawValue,
            "message": message
        ]
        if let spaces {
            dict["spaces"] = spaces.map { space in
                [
                    "id": space.id,
                    "name": space.name,
                    "emoji": space.emoji,
                    "tabs": space.tabCount,
                    "active": space.isActive,
                    "ephemeral": space.isEphemeral
                ] as [String: Any]
            }
        }
        return dict
    }
}

struct AgentSpaceSummary: Codable, Sendable, Equatable {
    let id: String
    let name: String
    let emoji: String
    let tabCount: Int
    let isActive: Bool
    let isEphemeral: Bool
}

struct AgentTabSummary: Codable, Sendable, Equatable {
    let id: String
    let shortID: String
    let title: String
    let url: String
    let spaceID: String
    let isActive: Bool
    let isLoading: Bool
    let isLite: Bool
    let isAgentControlled: Bool
}

struct AgentSnapshotNode: Codable, Sendable, Equatable {
    let ref: String
    let role: String
    let name: String
    let type: String?
    let value: String?
    let checked: Bool?
    let disabled: Bool
    let expanded: Bool?
    let href: String?
    let options: [String]?

    var fingerprint: String {
        [
            role,
            name,
            type ?? "",
            value ?? "",
            checked.map { $0 ? "1" : "0" } ?? "",
            disabled ? "1" : "0",
            expanded.map { $0 ? "1" : "0" } ?? "",
            href ?? ""
        ].joined(separator: "|")
    }

    var semanticKey: String {
        "\(role)|\(name)|\(type ?? "")|\(href ?? "")"
    }

    init(
        ref: String,
        role: String,
        name: String,
        type: String? = nil,
        value: String? = nil,
        checked: Bool? = nil,
        disabled: Bool = false,
        expanded: Bool? = nil,
        href: String? = nil,
        options: [String]? = nil
    ) {
        self.ref = ref
        self.role = role
        self.name = name
        self.type = type
        self.value = value
        self.checked = checked
        self.disabled = disabled
        self.expanded = expanded
        self.href = href
        self.options = options
    }

    init?(dictionary: [String: Any]) {
        guard let ref = dictionary["ref"] as? String,
              let role = dictionary["role"] as? String
        else {
            return nil
        }
        self.ref = ref
        self.role = role
        self.name = dictionary["name"] as? String ?? ""
        self.type = dictionary["type"] as? String
        self.value = dictionary["value"] as? String
        self.checked = dictionary["checked"] as? Bool
        self.disabled = dictionary["disabled"] as? Bool ?? false
        self.expanded = dictionary["expanded"] as? Bool
        self.href = dictionary["href"] as? String
        self.options = dictionary["options"] as? [String]
    }
}

struct AgentPageSnapshot: Sendable, Equatable {
    let tabShortID: String
    let url: String
    let title: String
    let width: Int
    let height: Int
    let scrollY: Int
    let scrollHeight: Int
    let belowFoldCount: Int
    let nodes: [AgentSnapshotNode]

    init(
        tabShortID: String,
        url: String,
        title: String,
        width: Int,
        height: Int,
        scrollY: Int,
        scrollHeight: Int,
        belowFoldCount: Int,
        nodes: [AgentSnapshotNode]
    ) {
        self.tabShortID = tabShortID
        self.url = url
        self.title = title
        self.width = width
        self.height = height
        self.scrollY = scrollY
        self.scrollHeight = scrollHeight
        self.belowFoldCount = belowFoldCount
        self.nodes = nodes
    }

    init?(tabShortID: String, dictionary: [String: Any]) {
        guard let url = dictionary["url"] as? String else { return nil }
        self.tabShortID = tabShortID
        self.url = url
        self.title = dictionary["title"] as? String ?? ""
        self.width = dictionary["width"] as? Int ?? 1280
        self.height = dictionary["height"] as? Int ?? 800
        self.scrollY = dictionary["scrollY"] as? Int ?? 0
        self.scrollHeight = dictionary["scrollHeight"] as? Int ?? 800
        self.belowFoldCount = dictionary["belowFoldCount"] as? Int ?? 0
        let rawNodes = dictionary["nodes"] as? [[String: Any]] ?? []
        self.nodes = rawNodes.compactMap { AgentSnapshotNode(dictionary: $0) }
    }
}
