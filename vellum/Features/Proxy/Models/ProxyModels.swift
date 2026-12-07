import Foundation

enum ProxyProtocol: String, Codable, CaseIterable, Hashable {
    case vless
    case vmess
    case trojan
    case shadowsocks
    case anytls
    case mieru
    case hysteria2
    case socks5
    case http
    case customSingBoxJSON
}

struct ProxyNode: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var protocolType: ProxyProtocol
    var server: String
    var port: Int
    var username: String?
    var password: String?
    var uuid: String?
    var method: String?
    var flow: String?
    var network: String?
    var tlsEnabled: Bool
    var serverName: String?
    var allowInsecure: Bool
    var alpn: [String]?
    var realityPublicKey: String?
    var realityShortId: String?
    var fingerprint: String?
    var wsPath: String?
    var wsHost: String?
    var grpcServiceName: String?
    var portsRange: String?
    var hopInterval: Int?
    var upMbps: Int?
    var downMbps: Int?
    var obfsType: String?
    var obfsPassword: String?
    var mieruTransport: String?
    var mieruMultiplexing: String?
    var rawOutboundJSON: String?
    var lastLatencyMs: Int?

    init(
        id: UUID = UUID(),
        name: String,
        protocolType: ProxyProtocol,
        server: String,
        port: Int,
        username: String? = nil,
        password: String? = nil,
        uuid: String? = nil,
        method: String? = nil,
        flow: String? = nil,
        network: String? = nil,
        tlsEnabled: Bool = false,
        serverName: String? = nil,
        allowInsecure: Bool = false,
        alpn: [String]? = nil,
        realityPublicKey: String? = nil,
        realityShortId: String? = nil,
        fingerprint: String? = nil,
        wsPath: String? = nil,
        wsHost: String? = nil,
        grpcServiceName: String? = nil,
        portsRange: String? = nil,
        hopInterval: Int? = nil,
        upMbps: Int? = nil,
        downMbps: Int? = nil,
        obfsType: String? = nil,
        obfsPassword: String? = nil,
        mieruTransport: String? = nil,
        mieruMultiplexing: String? = nil,
        rawOutboundJSON: String? = nil,
        lastLatencyMs: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.protocolType = protocolType
        self.server = server
        self.port = port
        self.username = username
        self.password = password
        self.uuid = uuid
        self.method = method
        self.flow = flow
        self.network = network
        self.tlsEnabled = tlsEnabled
        self.serverName = serverName
        self.allowInsecure = allowInsecure
        self.alpn = alpn
        self.realityPublicKey = realityPublicKey
        self.realityShortId = realityShortId
        self.fingerprint = fingerprint
        self.wsPath = wsPath
        self.wsHost = wsHost
        self.grpcServiceName = grpcServiceName
        self.portsRange = portsRange
        self.hopInterval = hopInterval
        self.upMbps = upMbps
        self.downMbps = downMbps
        self.obfsType = obfsType
        self.obfsPassword = obfsPassword
        self.mieruTransport = mieruTransport
        self.mieruMultiplexing = mieruMultiplexing
        self.rawOutboundJSON = rawOutboundJSON
        self.lastLatencyMs = lastLatencyMs
    }
}

struct ProxySubscription: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var sourceURL: String
    var isLocalFile: Bool
    var lastUpdated: Date?
    var nodes: [ProxyNode]

    init(
        id: UUID = UUID(),
        name: String,
        sourceURL: String,
        isLocalFile: Bool = false,
        lastUpdated: Date? = nil,
        nodes: [ProxyNode] = []
    ) {
        self.id = id
        self.name = name
        self.sourceURL = sourceURL
        self.isLocalFile = isLocalFile
        self.lastUpdated = lastUpdated
        self.nodes = nodes
    }
}

enum PreHopProxyReference: Codable, Equatable, Hashable {
    case savedProxy(UUID)
    case subscriptionNode(ProxyNode)
    case customSingBoxJSON(String)
}

struct SavedProxyProfile: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var primaryNode: ProxyNode
    var preHop: PreHopProxyReference?

    init(
        id: UUID = UUID(),
        name: String,
        primaryNode: ProxyNode,
        preHop: PreHopProxyReference? = nil
    ) {
        self.id = id
        self.name = name
        self.primaryNode = primaryNode
        self.preHop = preHop
    }
}

struct ProxyConnectionTestResult: Equatable {
    let exitIP: String
    let countryCode: String?
    let timezone: String?
    let latencyMs: Int
}
