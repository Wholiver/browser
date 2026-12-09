@testable import Lino
import XCTest

final class SpaceEnvironmentAndProxyTests: XCTestCase {
    func testMacDevicePresetsCountAndUniqueness() {
        XCTAssertEqual(MacDevicePreset.allPresets.count, 34)
        let uniqueIds = Set(MacDevicePreset.allPresets.map(\.id))
        XCTAssertEqual(uniqueIds.count, 34)

        let id1 = UUID()
        let presetA = MacDevicePreset.defaultPreset(for: id1)
        let presetB = MacDevicePreset.defaultPreset(for: id1)
        XCTAssertEqual(presetA.id, presetB.id)
    }

    func testShareLinkParsing() {
        let vless = "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=reality&sni=cdn.example.com&fp=chrome&pbk=pubKey123&sid=ab12&type=tcp#US-Reality"
        let parsedVLESS = ProxySubscriptionParser.parseShareLink(vless)
        XCTAssertEqual(parsedVLESS?.protocolType, .vless)
        XCTAssertEqual(parsedVLESS?.server, "example.com")
        XCTAssertEqual(parsedVLESS?.port, 443)
        XCTAssertEqual(parsedVLESS?.realityPublicKey, "pubKey123")
        XCTAssertEqual(parsedVLESS?.name, "US-Reality")

        let hy2 = "hysteria2://secret@hy.example.com:8443?sni=hy.example.com&mport=20000-30000#JP-Hy2"
        let parsedHy2 = ProxySubscriptionParser.parseShareLink(hy2)
        XCTAssertEqual(parsedHy2?.protocolType, .hysteria2)
        XCTAssertEqual(parsedHy2?.portsRange, "20000-30000")
        XCTAssertEqual(parsedHy2?.name, "JP-Hy2")
    }

    func testClashYAMLParsingIgnoresRulesAndParsesNodes() {
        let yaml = """
        port: 7890
        proxies:
          - name: "SG-Trojan"
            type: trojan
            server: sg.example.com
            port: 443
            password: pass
            sni: sg.example.com
          - {name: "US-SS", type: ss, server: us.example.com, port: 8388, cipher: aes-256-gcm, password: secret}
        rules:
          - MATCH,DIRECT
        """
        let nodes = ProxySubscriptionParser.parseClashYAML(yaml)
        XCTAssertEqual(nodes.count, 2)
        XCTAssertEqual(nodes[0].protocolType, .trojan)
        XCTAssertEqual(nodes[1].protocolType, .shadowsocks)
        XCTAssertEqual(nodes[1].method, "aes-256-gcm")
    }

    func testSingBoxConfigBuilderTwoHopChainAndFailClosedDirect() throws {
        let preHop = ProxyNode(name: "Pre", protocolType: .socks5, server: "10.0.0.1", port: 1080)
        let primary = ProxyNode(name: "Exit", protocolType: .http, server: "1.2.3.4", port: 8080)
        let saved = SavedProxyProfile(
            name: "Chained",
            primaryNode: primary,
            preHop: .subscriptionNode(preHop)
        )

        let chainData = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 12345,
            binding: .savedProxy(saved.id),
            savedProxies: [saved],
            physicalInterface: nil
        )
        let chainJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: chainData) as? [String: Any])
        let outbounds = try XCTUnwrap(chainJSON["outbounds"] as? [[String: Any]])
        let proxyOutbound = outbounds.first { ($0["tag"] as? String) == "proxy" }
        XCTAssertEqual(proxyOutbound?["detour"] as? String, "pre-hop")

        let dns = try XCTUnwrap(chainJSON["dns"] as? [String: Any])
        let dnsServers = try XCTUnwrap(dns["servers"] as? [[String: Any]])
        XCTAssertEqual(dnsServers.first?["type"] as? String, "https")
        XCTAssertEqual(dnsServers.first?["server"] as? String, "1.1.1.1")
        XCTAssertNil(dnsServers.first?["address"])
        XCTAssertTrue(dnsServers.contains(where: { ($0["tag"] as? String) == "local-dns" && ($0["type"] as? String) == "local" }))
        let chainRoute = try XCTUnwrap(chainJSON["route"] as? [String: Any])
        XCTAssertEqual(chainRoute["default_domain_resolver"] as? String, "local-dns")

        // Direct bypass with nil physical interface must fail closed to "block"
        let blockedData = try SingBoxConfigBuilder.buildConfigData(
            listenPort: 12346,
            binding: .direct(bypassSystemProxy: true),
            savedProxies: [],
            physicalInterface: nil
        )
        let blockedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: blockedData) as? [String: Any])
        let route = try XCTUnwrap(blockedJSON["route"] as? [String: Any])
        XCTAssertEqual(route["final"] as? String, "block")
    }

    func testBrowserEnvironmentScriptBuilder() {
        var settings = SpaceEnvironmentSettings(
            isIsolationEnabled: false,
            devicePresetId: "mbp16-m4max-16c"
        )
        XCTAssertTrue(BrowserEnvironmentScriptBuilder.userScripts(for: settings).isEmpty)

        settings.isIsolationEnabled = true
        settings.timezoneMode = .custom("Asia/Tokyo")
        settings.languageMode = .followTimezone
        let scripts = BrowserEnvironmentScriptBuilder.userScripts(for: settings)
        XCTAssertEqual(scripts.count, 1)
        XCTAssertTrue(scripts[0].source.contains("Asia/Tokyo"))
        XCTAssertTrue(scripts[0].source.contains("ja-JP"))
        XCTAssertTrue(scripts[0].source.contains("Apple M4 Max"))
        XCTAssertTrue(scripts[0].source.contains("CanvasRenderingContext2D"))
        XCTAssertTrue(scripts[0].source.contains("RTCPeerConnection"))
        XCTAssertTrue(scripts[0].source.contains("deviceMemory"))
        XCTAssertTrue(scripts[0].source.contains("createAnswer"))
        // Font isolation must keep the fontFamily setter but must NOT wrap setProperty (destroys JSC ICs).
        XCTAssertTrue(scripts[0].source.contains("set fontFamily"))
        XCTAssertFalse(scripts[0].source.contains("CSSStyleDeclaration.prototype.setProperty ="))
    }

    func testClashYAMLNestedPluginOptsDoesNotOverwriteTopLevelFields() {
        let yaml = """
        proxies:
          - name: "Nested-SS"
            type: ss
            server: ss.example.com
            port: 443
            cipher: aes-256-gcm
            password: real-password
            plugin: obfs
            plugin-opts:
              mode: tls
              type: bogus-nested-type
              password: bogus-nested-password
        """
        let nodes = ProxySubscriptionParser.parseClashYAML(yaml)
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes[0].protocolType, .shadowsocks)
        XCTAssertEqual(nodes[0].password, "real-password")
    }

    func testFingerprintingProfileUsesWebKitWebGLAndAppleVendor() {
        let script = BrowserPrivacyService.fingerprintingProtectionScriptSource()
        XCTAssertTrue(script.contains("WebKit WebGL"))
        XCTAssertTrue(script.contains("Apple Computer, Inc."))
        XCTAssertFalse(script.contains("OpenGL ES 2.0 Chromium"))
    }

    func testSingBoxRestartsWhenSavedProxyConfigChanges() throws {
        guard SingBoxManager.shared.binaryURL != nil else {
            throw XCTSkip("sing-box binary not bundled in test host")
        }
        let spaceId = UUID()
        defer { SingBoxManager.shared.stopInstance(for: spaceId) }

        let profileId = UUID()
        let node1 = ProxyNode(name: "N1", protocolType: .socks5, server: "127.0.0.1", port: 19001)
        let profile1 = SavedProxyProfile(id: profileId, name: "P1", primaryNode: node1)
        let binding: SpaceProxyBinding = .savedProxy(profileId)

        let port1 = SingBoxManager.shared.ensureProxyPort(for: spaceId, binding: binding, savedProxies: [profile1])
        XCTAssertNotNil(port1)
        XCTAssertEqual(
            SingBoxManager.shared.runningPortIfMatching(for: spaceId, binding: binding, savedProxies: [profile1]),
            port1
        )

        // Mutate the SavedProxyProfile referenced by the SAME binding UUID -> must detect config drift!
        let node2 = ProxyNode(name: "N1", protocolType: .socks5, server: "127.0.0.1", port: 19002)
        let profile2 = SavedProxyProfile(id: profileId, name: "P1", primaryNode: node2)
        XCTAssertNil(
            SingBoxManager.shared.runningPortIfMatching(for: spaceId, binding: binding, savedProxies: [profile2])
        )

        let port2 = SingBoxManager.shared.ensureProxyPort(for: spaceId, binding: binding, savedProxies: [profile2])
        XCTAssertNotNil(port2)
        XCTAssertEqual(
            SingBoxManager.shared.runningPortIfMatching(for: spaceId, binding: binding, savedProxies: [profile2]),
            port2
        )
    }
}
