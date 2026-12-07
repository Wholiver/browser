import Foundation

enum ProxySubscriptionError: LocalizedError {
    case invalidURL
    case httpError(Int)
    case emptyContent
    case unsupportedFormat

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return L10n.string("Invalid subscription URL or file path")
        case .httpError(let code):
            return L10n.format("Subscription request failed with HTTP %lld", code)
        case .emptyContent:
            return L10n.string("Subscription returned empty content")
        case .unsupportedFormat:
            return L10n.string("No supported proxy nodes found in subscription")
        }
    }
}

enum ProxySubscriptionParser {
    // MARK: - Fetch & Parse

    static func fetchAndParse(urlString: String, isLocalFile: Bool = false) async throws -> [ProxyNode] {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if isLocalFile || trimmed.hasPrefix("/") || trimmed.hasPrefix("file://") {
            let fileURL = trimmed.hasPrefix("file://")
                ? URL(string: trimmed)
                : URL(fileURLWithPath: trimmed)
            guard let fileURL else { throw ProxySubscriptionError.invalidURL }
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let nodes = parseContent(content)
            guard !nodes.isEmpty else { throw ProxySubscriptionError.unsupportedFormat }
            return nodes
        }

        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else {
            throw ProxySubscriptionError.invalidURL
        }

        let (content, statusCode) = try await downloadText(from: url, forceDirect: false)
        var finalContent = content
        if statusCode == 403 {
            let (retryContent, retryStatus) = try await downloadText(from: url, forceDirect: true)
            guard (200 ..< 300).contains(retryStatus) else {
                throw ProxySubscriptionError.httpError(retryStatus)
            }
            finalContent = retryContent
        } else if !(200 ..< 300).contains(statusCode) {
            throw ProxySubscriptionError.httpError(statusCode)
        }

        var nodes = parseContent(finalContent)

        // If remote subscription has Hysteria2 links that failed direct import, request Clash format and merge
        let rawLines = finalContent.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let hasFailedHy2 = rawLines.contains { line in
            (line.hasPrefix("hysteria2://") || line.hasPrefix("hy2://")) &&
                !nodes.contains(where: { $0.protocolType == .hysteria2 })
        }
        if hasFailedHy2, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            var items = comps.queryItems ?? []
            if !items.contains(where: { $0.name == "flag" }) {
                items.append(URLQueryItem(name: "flag", value: "clash"))
            }
            comps.queryItems = items
            if let clashURL = comps.url,
               let (clashText, clashStatus) = try? await downloadText(from: clashURL, forceDirect: false),
               (200 ..< 300).contains(clashStatus)
            {
                let clashNodes = parseClashYAML(clashText)
                if !clashNodes.isEmpty {
                    let existingNames = Set(nodes.map(\.name))
                    for node in clashNodes where !existingNames.contains(node.name) {
                        nodes.append(node)
                    }
                }
            }
        }

        guard !nodes.isEmpty else { throw ProxySubscriptionError.unsupportedFormat }
        return nodes
    }

    private static func downloadText(from url: URL, forceDirect: Bool) async throws -> (String, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        if forceDirect {
            config.connectionProxyDictionary = [:]
        }
        let session = URLSession(configuration: config)
        var request = URLRequest(url: url)
        request.setValue("clash.meta/1.18.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        return (text, status)
    }

    // MARK: - Content Dispatch

    static func parseContent(_ raw: String) -> [ProxyNode] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if trimmed.contains("proxies:") {
            let yamlNodes = parseClashYAML(trimmed)
            if !yamlNodes.isEmpty {
                return yamlNodes
            }
        }

        // Try base64 decode if no scheme markers present
        let decoded: String
        if !trimmed.contains("://"), let data = decodeBase64Flexible(trimmed),
           let str = String(data: data, encoding: .utf8), str.contains("://")
        {
            decoded = str
        } else {
            decoded = trimmed
        }

        return decoded
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .compactMap { parseShareLink($0) }
    }

    // MARK: - Share Link Parsers

    static func parseShareLink(_ line: String) -> ProxyNode? {
        if line.hasPrefix("vless://") {
            return parseVLESS(line)
        } else if line.hasPrefix("vmess://") {
            return parseVMess(line)
        } else if line.hasPrefix("trojan://") {
            return parseTrojan(line)
        } else if line.hasPrefix("ss://") {
            return parseShadowsocks(line)
        } else if line.hasPrefix("hysteria2://") || line.hasPrefix("hy2://") {
            return parseHysteria2(line)
        } else if line.hasPrefix("anytls://") {
            return parseAnyTLS(line)
        } else if line.hasPrefix("socks5://") || line.hasPrefix("socks://") {
            return parseSocksOrHTTP(line, protocolType: .socks5)
        } else if line.hasPrefix("http://") || line.hasPrefix("https://") {
            return parseSocksOrHTTP(line, protocolType: .http)
        }
        return nil
    }

    private static func parseVLESS(_ link: String) -> ProxyNode? {
        guard let comps = URLComponents(string: link),
              let host = comps.host, !host.isEmpty,
              let port = comps.port,
              let uuid = comps.user, !uuid.isEmpty
        else { return nil }

        let query = queryDict(comps)
        let name = comps.fragment?.removingPercentEncoding ?? "\(host):\(port)"
        let security = query["security"]?.lowercased() ?? "none"
        let tls = security == "tls" || security == "reality"

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .vless,
            server: host,
            port: port,
            uuid: uuid,
            flow: query["flow"],
            network: query["type"] ?? "tcp",
            tlsEnabled: tls,
            serverName: query["sni"] ?? query["peer"],
            allowInsecure: query["allowInsecure"] == "1" || query["insecure"] == "1",
            alpn: query["alpn"]?.split(separator: ",").map(String.init),
            realityPublicKey: query["pbk"],
            realityShortId: query["sid"],
            fingerprint: query["fp"],
            wsPath: query["path"],
            wsHost: query["host"],
            grpcServiceName: query["serviceName"]
        )
    }

    private static func parseVMess(_ link: String) -> ProxyNode? {
        let body = String(link.dropFirst("vmess://".count))
        guard let data = decodeBase64Flexible(body),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let host = json["add"] as? String, !host.isEmpty,
              let uuid = json["id"] as? String, !uuid.isEmpty
        else { return nil }

        let port: Int
        if let p = json["port"] as? Int {
            port = p
        } else if let pStr = json["port"] as? String, let p = Int(pStr) {
            port = p
        } else {
            return nil
        }

        let name = (json["ps"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tls = (json["tls"] as? String)?.lowercased() == "tls"
        let net = (json["net"] as? String)?.lowercased() ?? "tcp"

        return ProxyNode(
            name: (name?.isEmpty == false ? name! : "\(host):\(port)"),
            protocolType: .vmess,
            server: host,
            port: port,
            uuid: uuid,
            method: (json["scy"] as? String) ?? "auto",
            network: net,
            tlsEnabled: tls,
            serverName: json["sni"] as? String ?? json["host"] as? String,
            allowInsecure: false,
            fingerprint: json["fp"] as? String,
            wsPath: json["path"] as? String,
            wsHost: json["host"] as? String
        )
    }

    private static func parseTrojan(_ link: String) -> ProxyNode? {
        guard let comps = URLComponents(string: link),
              let host = comps.host, !host.isEmpty,
              let port = comps.port,
              let password = comps.user, !password.isEmpty
        else { return nil }

        let query = queryDict(comps)
        let name = comps.fragment?.removingPercentEncoding ?? "\(host):\(port)"

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .trojan,
            server: host,
            port: port,
            password: password,
            network: query["type"] ?? "tcp",
            tlsEnabled: true,
            serverName: query["sni"] ?? query["peer"],
            allowInsecure: query["allowInsecure"] == "1" || query["insecure"] == "1",
            alpn: query["alpn"]?.split(separator: ",").map(String.init),
            fingerprint: query["fp"],
            wsPath: query["path"],
            wsHost: query["host"],
            grpcServiceName: query["serviceName"]
        )
    }

    private static func parseShadowsocks(_ link: String) -> ProxyNode? {
        let withoutScheme = String(link.dropFirst("ss://".count))
        let parts = withoutScheme.split(separator: "#", maxSplits: 1)
        let name = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? "") : ""
        let mainPart = String(parts[0]).split(separator: "?", maxSplits: 1)[0]

        let userHost = mainPart.split(separator: "@", maxSplits: 1)
        var method = ""
        var password = ""
        var host = ""
        var port = 0

        if userHost.count == 2 {
            let userInfoRaw = String(userHost[0])
            let decodedUser: String
            if let data = decodeBase64Flexible(userInfoRaw), let str = String(data: data, encoding: .utf8) {
                decodedUser = str
            } else {
                decodedUser = userInfoRaw.removingPercentEncoding ?? userInfoRaw
            }
            let creds = decodedUser.split(separator: ":", maxSplits: 1)
            guard creds.count == 2 else { return nil }
            method = String(creds[0])
            password = String(creds[1])

            let hp = parseHostPort(String(userHost[1]))
            guard let h = hp.host, let p = hp.port else { return nil }
            host = h
            port = p
        } else if let data = decodeBase64Flexible(String(mainPart)),
                  let decoded = String(data: data, encoding: .utf8)
        {
            let uh = decoded.split(separator: "@", maxSplits: 1)
            guard uh.count == 2 else { return nil }
            let creds = uh[0].split(separator: ":", maxSplits: 1)
            guard creds.count == 2 else { return nil }
            method = String(creds[0])
            password = String(creds[1])
            let hp = parseHostPort(String(uh[1]))
            guard let h = hp.host, let p = hp.port else { return nil }
            host = h
            port = p
        } else {
            return nil
        }

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .shadowsocks,
            server: host,
            port: port,
            password: password,
            method: method
        )
    }

    private static func parseHysteria2(_ link: String) -> ProxyNode? {
        let normalized = link.hasPrefix("hy2://")
            ? "hysteria2://" + link.dropFirst("hy2://".count)
            : link
        guard let comps = URLComponents(string: normalized),
              let host = comps.host, !host.isEmpty
        else { return nil }

        let port = comps.port ?? 443
        let password = comps.user ?? ""
        let query = queryDict(comps)
        let name = comps.fragment?.removingPercentEncoding ?? "\(host):\(port)"

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .hysteria2,
            server: host,
            port: port,
            password: password,
            tlsEnabled: true,
            serverName: query["sni"],
            allowInsecure: query["insecure"] == "1" || query["allowInsecure"] == "1",
            portsRange: query["mport"],
            obfsType: query["obfs"],
            obfsPassword: query["obfs-password"]
        )
    }

    private static func parseAnyTLS(_ link: String) -> ProxyNode? {
        guard let comps = URLComponents(string: link),
              let host = comps.host, !host.isEmpty
        else { return nil }

        let port = comps.port ?? 443
        let password = comps.user ?? ""
        let query = queryDict(comps)
        let name = comps.fragment?.removingPercentEncoding ?? "\(host):\(port)"

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: .anytls,
            server: host,
            port: port,
            password: password,
            tlsEnabled: true,
            serverName: query["sni"],
            allowInsecure: query["insecure"] == "1" || query["allowInsecure"] == "1",
            fingerprint: query["fp"]
        )
    }

    private static func parseSocksOrHTTP(_ link: String, protocolType: ProxyProtocol) -> ProxyNode? {
        guard let comps = URLComponents(string: link),
              let host = comps.host, !host.isEmpty
        else { return nil }
        let defaultPort = protocolType == .socks5 ? 1080 : (comps.scheme == "https" ? 443 : 8080)
        let port = comps.port ?? defaultPort
        let name = comps.fragment?.removingPercentEncoding ?? "\(host):\(port)"

        return ProxyNode(
            name: name.isEmpty ? "\(host):\(port)" : name,
            protocolType: protocolType,
            server: host,
            port: port,
            username: comps.user,
            password: comps.password,
            tlsEnabled: comps.scheme == "https"
        )
    }

    // MARK: - Clash YAML Parser (Nodes Only)

    static func parseClashYAML(_ yaml: String) -> [ProxyNode] {
        let lines = yaml.components(separatedBy: .newlines)
        var inProxiesSection = false
        var itemBlocks: [[String: String]] = []
        var currentItem: [String: String]?
        var listItemIndent: Int?
        var itemKeyIndent: Int?
        var currentSection: String?
        var currentSubSection: String?
        var currentSubSectionIndent: Int?

        func applyNestedKey(_ key: String, value: String, section: String, subSection: String?) {
            guard !value.isEmpty else { return }
            let lowerKey = key.lowercased()
            switch section {
            case "ws-opts", "h2-opts", "http-opts":
                if subSection == "headers", lowerKey == "host" {
                    currentItem?["Host"] = value
                } else if subSection == nil, lowerKey == "path" {
                    currentItem?["path"] = value
                } else if subSection == nil, lowerKey == "host" {
                    currentItem?["Host"] = value
                }
            case "grpc-opts":
                if lowerKey == "grpc-service-name" {
                    currentItem?["grpc-service-name"] = value
                }
            case "reality-opts":
                if lowerKey == "public-key" {
                    currentItem?["public-key"] = value
                } else if lowerKey == "short-id" {
                    currentItem?["short-id"] = value
                }
            default:
                // Ignore other nested blocks (e.g., plugin-opts, smux, etc.) so they never overwrite top-level keys.
                break
            }
        }

        func applyInlineNestedMap(_ rawMap: String, section: String) {
            let parsed = parseInlineYAMLMap(rawMap)
            for (subKey, subVal) in parsed {
                if subKey.lowercased() == "headers", subVal.hasPrefix("{"), subVal.hasSuffix("}") {
                    let headers = parseInlineYAMLMap(subVal)
                    for (hk, hv) in headers {
                        applyNestedKey(hk, value: hv, section: section, subSection: "headers")
                    }
                } else {
                    applyNestedKey(subKey, value: subVal, section: section, subSection: nil)
                }
            }
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            let indent = rawLine.prefix(while: { $0 == " " }).count

            if !inProxiesSection {
                if trimmed == "proxies:" || trimmed.hasPrefix("proxies:") {
                    inProxiesSection = true
                }
                continue
            }

            if indent == 0, !trimmed.hasPrefix("-") {
                // Reached next top-level key (e.g., proxy-groups:, rules:)
                break
            }

            let isListSequenceItem = trimmed.hasPrefix("- ") || trimmed == "-"
            let isTopLevelProxyItem = isListSequenceItem && (listItemIndent == nil || indent <= listItemIndent!)

            if isTopLevelProxyItem, trimmed.hasPrefix("- {"), trimmed.hasSuffix("}") {
                // Inline flow-style YAML map: - {name: ..., type: ..., server: ..., port: ...}
                if listItemIndent == nil { listItemIndent = indent }
                if let item = currentItem { itemBlocks.append(item); currentItem = nil }
                itemKeyIndent = nil
                currentSection = nil
                currentSubSection = nil
                currentSubSectionIndent = nil
                let inline = parseInlineYAMLMap(String(trimmed.dropFirst(2)))
                if !inline.isEmpty { itemBlocks.append(inline) }
                continue
            }

            if isTopLevelProxyItem {
                if listItemIndent == nil { listItemIndent = indent }
                if let item = currentItem { itemBlocks.append(item) }
                currentItem = [:]
                currentSection = nil
                currentSubSection = nil
                currentSubSectionIndent = nil

                let afterDash = rawLine.dropFirst(indent + 1)
                let spacesAfterDash = afterDash.prefix(while: { $0 == " " }).count
                let rest = afterDash.trimmingCharacters(in: .whitespaces)
                if rest.isEmpty {
                    itemKeyIndent = nil
                } else {
                    itemKeyIndent = indent + 1 + spacesAfterDash
                    if let (k, v) = splitYAMLKeyValue(rest) {
                        if v.isEmpty {
                            currentSection = k.lowercased()
                        } else if v.hasPrefix("{"), v.hasSuffix("}") {
                            applyInlineNestedMap(v, section: k.lowercased())
                        } else {
                            currentItem?[k] = v
                        }
                    }
                }
                continue
            }

            guard currentItem != nil, let baseListIndent = listItemIndent, indent > baseListIndent else {
                continue
            }

            // Nested sequence element (e.g., alpn: \n  - h2): do not start a new proxy item or overwrite keys
            if isListSequenceItem {
                continue
            }

            if itemKeyIndent == nil {
                itemKeyIndent = indent
            }
            guard let topKeyIndent = itemKeyIndent else { continue }

            if indent <= topKeyIndent {
                // Back at top-level keys of the current proxy item
                currentSection = nil
                currentSubSection = nil
                currentSubSectionIndent = nil
                if let (k, v) = splitYAMLKeyValue(trimmed) {
                    if v.isEmpty {
                        currentSection = k.lowercased()
                    } else if v.hasPrefix("{"), v.hasSuffix("}") {
                        applyInlineNestedMap(v, section: k.lowercased())
                    } else {
                        currentItem?[k] = v
                    }
                }
            } else if let section = currentSection {
                // Indented nested key under `section` (e.g., ws-opts, grpc-opts, reality-opts, plugin-opts)
                if let subIndent = currentSubSectionIndent, indent <= subIndent {
                    currentSubSection = nil
                    currentSubSectionIndent = nil
                }
                if let (k, v) = splitYAMLKeyValue(trimmed) {
                    if v.isEmpty {
                        currentSubSection = k.lowercased()
                        currentSubSectionIndent = indent
                    } else if v.hasPrefix("{"), v.hasSuffix("}"), k.lowercased() == "headers" {
                        let headers = parseInlineYAMLMap(v)
                        for (hk, hv) in headers {
                            applyNestedKey(hk, value: hv, section: section, subSection: "headers")
                        }
                    } else {
                        applyNestedKey(k, value: v, section: section, subSection: currentSubSection)
                    }
                }
            }
        }
        if let item = currentItem { itemBlocks.append(item) }

        return itemBlocks.compactMap { clashDictToNode($0) }
    }

    private static func clashDictToNode(_ dict: [String: String]) -> ProxyNode? {
        guard let type = dict["type"]?.lowercased(),
              let server = dict["server"], !server.isEmpty,
              let portStr = dict["port"], let port = Int(portStr)
        else { return nil }

        let name = dict["name"] ?? "\(server):\(port)"
        let tls = dict["tls"]?.lowercased() == "true"
        let skipCert = dict["skip-cert-verify"]?.lowercased() == "true"
        let sni = dict["sni"] ?? dict["servername"]
        let fp = dict["client-fingerprint"] ?? dict["fingerprint"]

        switch type {
        case "http", "https":
            return ProxyNode(
                name: name,
                protocolType: .http,
                server: server,
                port: port,
                username: dict["username"],
                password: dict["password"],
                tlsEnabled: type == "https" || tls,
                serverName: sni,
                allowInsecure: skipCert
            )
        case "socks5":
            return ProxyNode(
                name: name,
                protocolType: .socks5,
                server: server,
                port: port,
                username: dict["username"],
                password: dict["password"],
                tlsEnabled: tls,
                serverName: sni,
                allowInsecure: skipCert
            )
        case "ss":
            return ProxyNode(
                name: name,
                protocolType: .shadowsocks,
                server: server,
                port: port,
                password: dict["password"],
                method: dict["cipher"]
            )
        case "vmess":
            return ProxyNode(
                name: name,
                protocolType: .vmess,
                server: server,
                port: port,
                uuid: dict["uuid"],
                method: dict["cipher"] ?? "auto",
                network: dict["network"] ?? "tcp",
                tlsEnabled: tls,
                serverName: sni,
                allowInsecure: skipCert,
                fingerprint: fp,
                wsPath: dict["path"],
                wsHost: dict["Host"]
            )
        case "trojan":
            return ProxyNode(
                name: name,
                protocolType: .trojan,
                server: server,
                port: port,
                password: dict["password"],
                network: dict["network"] ?? "tcp",
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: skipCert,
                fingerprint: fp,
                wsPath: dict["path"],
                wsHost: dict["Host"],
                grpcServiceName: dict["grpc-service-name"]
            )
        case "vless":
            return ProxyNode(
                name: name,
                protocolType: .vless,
                server: server,
                port: port,
                uuid: dict["uuid"],
                flow: dict["flow"],
                network: dict["network"] ?? "tcp",
                tlsEnabled: tls || dict["public-key"] != nil,
                serverName: sni,
                allowInsecure: skipCert,
                realityPublicKey: dict["public-key"],
                realityShortId: dict["short-id"],
                fingerprint: fp,
                wsPath: dict["path"],
                wsHost: dict["Host"],
                grpcServiceName: dict["grpc-service-name"]
            )
        case "anytls":
            return ProxyNode(
                name: name,
                protocolType: .anytls,
                server: server,
                port: port,
                password: dict["password"],
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: skipCert,
                fingerprint: fp
            )
        case "mieru":
            return ProxyNode(
                name: name,
                protocolType: .mieru,
                server: server,
                port: port,
                username: dict["username"],
                password: dict["password"],
                portsRange: dict["port-range"],
                mieruTransport: dict["transport"] ?? "TCP",
                mieruMultiplexing: dict["multiplexing"] ?? "MULTIPLEXING_LOW"
            )
        case "hysteria2":
            return ProxyNode(
                name: name,
                protocolType: .hysteria2,
                server: server,
                port: port,
                password: dict["password"],
                tlsEnabled: true,
                serverName: sni,
                allowInsecure: skipCert,
                portsRange: dict["ports"],
                hopInterval: dict["hop-interval"].flatMap(Int.init),
                upMbps: parseMbps(dict["up"]),
                downMbps: parseMbps(dict["down"]),
                obfsType: dict["obfs"],
                obfsPassword: dict["obfs-password"]
            )
        default:
            return nil
        }
    }

    // MARK: - Helpers

    private static func parseInlineYAMLMap(_ text: String) -> [String: String] {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("{") { trimmed.removeFirst() }
        if trimmed.hasSuffix("}") { trimmed.removeLast() }
        var result: [String: String] = [:]
        var current = ""
        var depth = 0
        var inQuotes = false
        var quoteChar: Character = "\""

        for char in trimmed {
            if (char == "\"" || char == "'") && depth == 0 {
                if inQuotes && char == quoteChar {
                    inQuotes = false
                } else if !inQuotes {
                    inQuotes = true
                    quoteChar = char
                }
                current.append(char)
            } else if !inQuotes && (char == "{" || char == "[") {
                depth += 1
                current.append(char)
            } else if !inQuotes && (char == "}" || char == "]") {
                depth = max(0, depth - 1)
                current.append(char)
            } else if !inQuotes && depth == 0 && char == "," {
                if let (k, v) = splitYAMLKeyValue(current.trimmingCharacters(in: .whitespaces)) {
                    result[k] = v
                }
                current = ""
            } else {
                current.append(char)
            }
        }
        if let (k, v) = splitYAMLKeyValue(current.trimmingCharacters(in: .whitespaces)) {
            result[k] = v
        }
        return result
    }

    private static func splitYAMLKeyValue(_ line: String) -> (String, String)? {
        guard let colonIdx = line.firstIndex(of: ":") else { return nil }
        let key = String(line[..<colonIdx]).trimmingCharacters(in: .whitespaces)
        var val = String(line[line.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
        if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
            if val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }
        }
        guard !key.isEmpty else { return nil }
        return (key, val)
    }

    private static func parseMbps(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let digits = raw.filter(\.isNumber)
        return Int(digits)
    }

    private static func queryDict(_ comps: URLComponents) -> [String: String] {
        var dict: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            if let value = item.value {
                dict[item.name] = value
            }
        }
        return dict
    }

    private static func parseHostPort(_ raw: String) -> (host: String?, port: Int?) {
        if raw.hasPrefix("["), let closeBracket = raw.firstIndex(of: "]") {
            let host = String(raw[raw.index(after: raw.startIndex) ..< closeBracket])
            let rest = raw[raw.index(after: closeBracket)...]
            if rest.hasPrefix(":"), let port = Int(rest.dropFirst()) {
                return (host, port)
            }
            return (host, nil)
        }
        let parts = raw.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let port = Int(parts[1]) else { return (nil, nil) }
        return (String(parts[0]), port)
    }

    private static func decodeBase64Flexible(_ raw: String) -> Data? {
        var base64 = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}
