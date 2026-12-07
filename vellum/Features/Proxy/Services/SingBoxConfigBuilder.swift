import Foundation

enum SingBoxConfigBuilder {
    static func buildConfigData(
        listenPort: Int,
        binding: SpaceProxyBinding,
        savedProxies: [SavedProxyProfile],
        physicalInterface: String?
    ) throws -> Data {
        var outbounds: [[String: Any]] = []
        var defaultOutboundTag = "proxy"

        switch binding {
        case .system:
            defaultOutboundTag = "direct"
            outbounds.append(["type": "direct", "tag": "direct"])

        case .direct(let bypassSystemProxy):
            if bypassSystemProxy {
                guard let iface = physicalInterface, !iface.isEmpty else {
                    // Fail-closed: no physical interface available -> block traffic
                    defaultOutboundTag = "block"
                    outbounds.append(["type": "block", "tag": "block"])
                    break
                }
                defaultOutboundTag = "direct"
                outbounds.append([
                    "type": "direct",
                    "tag": "direct",
                    "bind_interface": iface
                ])
            } else {
                defaultOutboundTag = "direct"
                outbounds.append(["type": "direct", "tag": "direct"])
            }

        case .node(let node):
            outbounds.append(try buildOutbound(from: node, tag: "proxy", detourTag: nil))

        case .savedProxy(let profileId):
            guard let profile = savedProxies.first(where: { $0.id == profileId }) else {
                defaultOutboundTag = "block"
                outbounds.append(["type": "block", "tag": "block"])
                break
            }

            if let preHop = profile.preHop {
                let preHopOutbound = try buildPreHopOutbound(
                    preHop,
                    tag: "pre-hop",
                    savedProxies: savedProxies
                )
                outbounds.append(try buildOutbound(from: profile.primaryNode, tag: "proxy", detourTag: "pre-hop"))
                outbounds.append(preHopOutbound)
            } else {
                outbounds.append(try buildOutbound(from: profile.primaryNode, tag: "proxy", detourTag: nil))
            }
        }

        if !outbounds.contains(where: { ($0["tag"] as? String) == "block" }) {
            outbounds.append(["type": "block", "tag": "block"])
        }

        let config: [String: Any] = [
            "log": ["level": "warn"],
            "dns": [
                "servers": [
                    [
                        "tag": "remote-dns",
                        "type": "https",
                        "server": "1.1.1.1",
                        "detour": defaultOutboundTag
                    ],
                    [
                        "tag": "local-dns",
                        "type": "local"
                    ]
                ],
                "final": "remote-dns",
                "strategy": "prefer_ipv4",
                "cache_capacity": 4096
            ],
            "inbounds": [
                [
                    "type": "socks",
                    "tag": "socks-in",
                    "listen": "127.0.0.1",
                    "listen_port": listenPort
                ]
            ],
            "outbounds": outbounds,
            "route": [
                "final": defaultOutboundTag,
                "default_domain_resolver": "local-dns"
            ]
        ]

        return try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
    }

    private static func buildPreHopOutbound(
        _ ref: PreHopProxyReference,
        tag: String,
        savedProxies: [SavedProxyProfile]
    ) throws -> [String: Any] {
        switch ref {
        case .savedProxy(let id):
            guard let found = savedProxies.first(where: { $0.id == id }) else {
                return ["type": "block", "tag": tag]
            }
            return try buildOutbound(from: found.primaryNode, tag: tag, detourTag: nil)
        case .subscriptionNode(let node):
            return try buildOutbound(from: node, tag: tag, detourTag: nil)
        case .customSingBoxJSON(let rawJSON):
            guard let data = rawJSON.data(using: .utf8),
                  var dict = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                return ["type": "block", "tag": tag]
            }
            dict["tag"] = tag
            return dict
        }
    }

    static func buildOutbound(
        from node: ProxyNode,
        tag: String,
        detourTag: String?
    ) throws -> [String: Any] {
        if node.protocolType == .customSingBoxJSON,
           let raw = node.rawOutboundJSON,
           let data = raw.data(using: .utf8),
           var dict = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            dict["tag"] = tag
            if let detourTag { dict["detour"] = detourTag }
            return dict
        }

        var dict: [String: Any] = [
            "tag": tag,
            "server": node.server,
            "server_port": node.port
        ]
        if let detourTag {
            dict["detour"] = detourTag
        }

        switch node.protocolType {
        case .socks5:
            dict["type"] = "socks"
            dict["version"] = "5"
            if let user = node.username, !user.isEmpty { dict["username"] = user }
            if let pass = node.password, !pass.isEmpty { dict["password"] = pass }

        case .http:
            dict["type"] = "http"
            if let user = node.username, !user.isEmpty { dict["username"] = user }
            if let pass = node.password, !pass.isEmpty { dict["password"] = pass }
            if node.tlsEnabled {
                dict["tls"] = buildTLS(node)
            }

        case .shadowsocks:
            dict["type"] = "shadowsocks"
            dict["method"] = node.method ?? "aes-256-gcm"
            dict["password"] = node.password ?? ""

        case .vmess:
            dict["type"] = "vmess"
            dict["uuid"] = node.uuid ?? ""
            dict["security"] = node.method ?? "auto"
            if node.tlsEnabled { dict["tls"] = buildTLS(node) }
            if let transport = buildTransport(node) { dict["transport"] = transport }

        case .vless:
            dict["type"] = "vless"
            dict["uuid"] = node.uuid ?? ""
            if let flow = node.flow, !flow.isEmpty { dict["flow"] = flow }
            if node.tlsEnabled || node.realityPublicKey != nil {
                dict["tls"] = buildTLS(node)
            }
            if let transport = buildTransport(node) { dict["transport"] = transport }

        case .trojan:
            dict["type"] = "trojan"
            dict["password"] = node.password ?? ""
            dict["tls"] = buildTLS(node)
            if let transport = buildTransport(node) { dict["transport"] = transport }

        case .anytls:
            dict["type"] = "anytls"
            dict["password"] = node.password ?? ""
            dict["tls"] = buildTLS(node)

        case .hysteria2:
            dict["type"] = "hysteria2"
            dict["password"] = node.password ?? ""
            if let up = node.upMbps { dict["up_mbps"] = up }
            if let down = node.downMbps { dict["down_mbps"] = down }
            if let ports = node.portsRange, !ports.isEmpty {
                dict["server_ports"] = [ports]
                dict.removeValue(forKey: "server_port")
            }
            if let hop = node.hopInterval { dict["hop_interval"] = "\(hop)s" }
            if let obfsType = node.obfsType, !obfsType.isEmpty {
                dict["obfs"] = [
                    "type": obfsType,
                    "password": node.obfsPassword ?? ""
                ]
            }
            dict["tls"] = buildTLS(node)

        case .mieru:
            dict["type"] = "mieru"
            if let user = node.username { dict["username"] = user }
            if let pass = node.password { dict["password"] = pass }
            dict["transport"] = node.mieruTransport ?? "TCP"
            dict["multiplexing"] = node.mieruMultiplexing ?? "MULTIPLEXING_LOW"
            if let portsRange = node.portsRange, !portsRange.isEmpty {
                dict["server_ports"] = [portsRange]
                dict.removeValue(forKey: "server_port")
            }

        case .customSingBoxJSON:
            break
        }

        return dict
    }

    private static func buildTLS(_ node: ProxyNode) -> [String: Any] {
        var tls: [String: Any] = ["enabled": true]
        if let sni = node.serverName, !sni.isEmpty {
            tls["server_name"] = sni
        }
        if node.allowInsecure {
            tls["insecure"] = true
        }
        if let alpn = node.alpn, !alpn.isEmpty {
            tls["alpn"] = alpn
        }
        if let fp = node.fingerprint, !fp.isEmpty {
            tls["utls"] = [
                "enabled": true,
                "fingerprint": fp
            ]
        }
        if let pbk = node.realityPublicKey, !pbk.isEmpty {
            var reality: [String: Any] = [
                "enabled": true,
                "public_key": pbk
            ]
            if let sid = node.realityShortId {
                reality["short_id"] = sid
            }
            tls["reality"] = reality
        }
        return tls
    }

    private static func buildTransport(_ node: ProxyNode) -> [String: Any]? {
        switch node.network?.lowercased() {
        case "ws":
            var ws: [String: Any] = ["type": "ws"]
            if let path = node.wsPath, !path.isEmpty { ws["path"] = path }
            if let host = node.wsHost, !host.isEmpty {
                ws["headers"] = ["Host": host]
            }
            return ws
        case "grpc":
            var grpc: [String: Any] = ["type": "grpc"]
            if let service = node.grpcServiceName, !service.isEmpty {
                grpc["service_name"] = service
            }
            return grpc
        case "http", "h2":
            var http: [String: Any] = ["type": "http"]
            if let path = node.wsPath, !path.isEmpty { http["path"] = path }
            if let host = node.wsHost, !host.isEmpty { http["host"] = [host] }
            return http
        default:
            return nil
        }
    }
}
