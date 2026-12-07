import Foundation

struct MacDevicePreset: Identifiable, Codable, Equatable, Hashable {
    enum Category: String, Codable, CaseIterable {
        case macBookPro = "MacBook Pro"
        case macBookAir = "MacBook Air"
        case iMac = "iMac"
        case macStudio = "Mac Studio"
        case macMini = "Mac mini"
        case macPro = "Mac Pro"
    }

    enum ColorGamut: String, Codable, Hashable {
        case p3
        case srgb
    }

    let id: String
    let displayName: String
    let category: Category
    let screenWidth: Int
    let screenHeight: Int
    let availHeightOffset: Int
    let devicePixelRatio: Double
    let colorGamut: ColorGamut
    let supportsHDR: Bool
    let hardwareConcurrency: Int
    let deviceMemory: Int
    let webglVendor: String
    let webglRenderer: String
    let userAgent: String

    var resolutionLabel: String {
        "\(screenWidth)x\(screenHeight) @\(Int(devicePixelRatio))x"
    }

    static let allPresets: [MacDevicePreset] = [
        // MARK: - MacBook Pro 16" (Apple Silicon XDR) - 8 models
        MacDevicePreset(
            id: "mbp16-m4max-16c",
            displayName: "MacBook Pro 16\" (M4 Max, 16-core)",
            category: .macBookPro,
            screenWidth: 1728,
            screenHeight: 1117,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 16,
            deviceMemory: 64,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M4 Max, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp16-m4max-14c",
            displayName: "MacBook Pro 16\" (M4 Max, 14-core)",
            category: .macBookPro,
            screenWidth: 1728,
            screenHeight: 1117,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 14,
            deviceMemory: 36,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M4 Max, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp16-m4pro-14c",
            displayName: "MacBook Pro 16\" (M4 Pro, 14-core)",
            category: .macBookPro,
            screenWidth: 1728,
            screenHeight: 1117,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 14,
            deviceMemory: 24,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M4 Pro, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp16-m3max-16c",
            displayName: "MacBook Pro 16\" (M3 Max, 16-core)",
            category: .macBookPro,
            screenWidth: 1728,
            screenHeight: 1117,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 16,
            deviceMemory: 48,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3 Max, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp16-m3pro-12c",
            displayName: "MacBook Pro 16\" (M3 Pro, 12-core)",
            category: .macBookPro,
            screenWidth: 1728,
            screenHeight: 1117,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 12,
            deviceMemory: 18,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3 Pro, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp16-m2max-12c",
            displayName: "MacBook Pro 16\" (M2 Max, 12-core)",
            category: .macBookPro,
            screenWidth: 1728,
            screenHeight: 1117,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 12,
            deviceMemory: 32,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2 Max, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp16-m2pro-12c",
            displayName: "MacBook Pro 16\" (M2 Pro, 12-core)",
            category: .macBookPro,
            screenWidth: 1728,
            screenHeight: 1117,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 12,
            deviceMemory: 16,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2 Pro, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp16-m1max-10c",
            displayName: "MacBook Pro 16\" (M1 Max, 10-core)",
            category: .macBookPro,
            screenWidth: 1728,
            screenHeight: 1117,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 10,
            deviceMemory: 32,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M1 Max, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),

        // MARK: - MacBook Pro 14" (Apple Silicon XDR) - 8 models
        MacDevicePreset(
            id: "mbp14-m4max-14c",
            displayName: "MacBook Pro 14\" (M4 Max, 14-core)",
            category: .macBookPro,
            screenWidth: 1512,
            screenHeight: 982,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 14,
            deviceMemory: 36,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M4 Max, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp14-m4pro-12c",
            displayName: "MacBook Pro 14\" (M4 Pro, 12-core)",
            category: .macBookPro,
            screenWidth: 1512,
            screenHeight: 982,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 12,
            deviceMemory: 24,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M4 Pro, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp14-m4-10c",
            displayName: "MacBook Pro 14\" (M4, 10-core)",
            category: .macBookPro,
            screenWidth: 1512,
            screenHeight: 982,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 10,
            deviceMemory: 16,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M4, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp14-m3max-14c",
            displayName: "MacBook Pro 14\" (M3 Max, 14-core)",
            category: .macBookPro,
            screenWidth: 1512,
            screenHeight: 982,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 14,
            deviceMemory: 36,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3 Max, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp14-m3pro-11c",
            displayName: "MacBook Pro 14\" (M3 Pro, 11-core)",
            category: .macBookPro,
            screenWidth: 1512,
            screenHeight: 982,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 11,
            deviceMemory: 18,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3 Pro, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp14-m3-8c",
            displayName: "MacBook Pro 14\" (M3, 8-core)",
            category: .macBookPro,
            screenWidth: 1512,
            screenHeight: 982,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 8,
            deviceMemory: 16,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp14-m2pro-10c",
            displayName: "MacBook Pro 14\" (M2 Pro, 10-core)",
            category: .macBookPro,
            screenWidth: 1512,
            screenHeight: 982,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 10,
            deviceMemory: 16,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2 Pro, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mbp14-m1pro-8c",
            displayName: "MacBook Pro 14\" (M1 Pro, 8-core)",
            category: .macBookPro,
            screenWidth: 1512,
            screenHeight: 982,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 8,
            deviceMemory: 16,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M1 Pro, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),

        // MARK: - MacBook Air 15" & 13" - 6 models
        MacDevicePreset(
            id: "mba15-m3-8c",
            displayName: "MacBook Air 15\" (M3, 8-core)",
            category: .macBookAir,
            screenWidth: 1440,
            screenHeight: 932,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 8,
            deviceMemory: 16,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mba15-m2-8c",
            displayName: "MacBook Air 15\" (M2, 8-core)",
            category: .macBookAir,
            screenWidth: 1440,
            screenHeight: 932,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 8,
            deviceMemory: 8,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mba13-m3-8c",
            displayName: "MacBook Air 13\" (M3, 8-core)",
            category: .macBookAir,
            screenWidth: 1470,
            screenHeight: 956,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 8,
            deviceMemory: 16,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mba13-m2-8c",
            displayName: "MacBook Air 13\" (M2, 8-core)",
            category: .macBookAir,
            screenWidth: 1470,
            screenHeight: 956,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 8,
            deviceMemory: 8,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mba13-m1-8c",
            displayName: "MacBook Air 13\" (M1, 8-core)",
            category: .macBookAir,
            screenWidth: 1440,
            screenHeight: 900,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 8,
            deviceMemory: 8,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M1, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mba15-m3-24g",
            displayName: "MacBook Air 15\" (M3, 24GB)",
            category: .macBookAir,
            screenWidth: 1710,
            screenHeight: 1107,
            availHeightOffset: 38,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 8,
            deviceMemory: 24,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),

        // MARK: - iMac 24" 4.5K - 4 models
        MacDevicePreset(
            id: "imac24-m4-10c",
            displayName: "iMac 24\" 4.5K (M4, 10-core)",
            category: .iMac,
            screenWidth: 2240,
            screenHeight: 1260,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 10,
            deviceMemory: 16,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M4, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "imac24-m4-8c",
            displayName: "iMac 24\" 4.5K (M4, 8-core)",
            category: .iMac,
            screenWidth: 2240,
            screenHeight: 1260,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 8,
            deviceMemory: 16,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M4, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "imac24-m3-8c",
            displayName: "iMac 24\" 4.5K (M3, 8-core)",
            category: .iMac,
            screenWidth: 2240,
            screenHeight: 1260,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 8,
            deviceMemory: 8,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M3, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "imac24-m1-8c",
            displayName: "iMac 24\" 4.5K (M1, 8-core)",
            category: .iMac,
            screenWidth: 2240,
            screenHeight: 1260,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 8,
            deviceMemory: 8,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M1, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),

        // MARK: - Mac Studio + 5K Studio Display - 4 models
        MacDevicePreset(
            id: "studio-m2ultra-24c",
            displayName: "Mac Studio (M2 Ultra) + 5K Studio Display",
            category: .macStudio,
            screenWidth: 2560,
            screenHeight: 1440,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 24,
            deviceMemory: 64,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2 Ultra, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "studio-m2max-12c",
            displayName: "Mac Studio (M2 Max) + 5K Studio Display",
            category: .macStudio,
            screenWidth: 2560,
            screenHeight: 1440,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 12,
            deviceMemory: 32,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2 Max, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "studio-m1ultra-20c",
            displayName: "Mac Studio (M1 Ultra) + 5K Studio Display",
            category: .macStudio,
            screenWidth: 2560,
            screenHeight: 1440,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 20,
            deviceMemory: 64,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M1 Ultra, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "studio-m1max-10c",
            displayName: "Mac Studio (M1 Max) + 5K Studio Display",
            category: .macStudio,
            screenWidth: 2560,
            screenHeight: 1440,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 10,
            deviceMemory: 32,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M1 Max, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),

        // MARK: - Mac mini (4K Retina) - 2 models
        MacDevicePreset(
            id: "mini-m4pro-14c",
            displayName: "Mac mini (M4 Pro, 14-core) + 4K Retina",
            category: .macMini,
            screenWidth: 1920,
            screenHeight: 1080,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 14,
            deviceMemory: 24,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M4 Pro, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "mini-m4-10c",
            displayName: "Mac mini (M4, 10-core) + 4K Retina",
            category: .macMini,
            screenWidth: 1920,
            screenHeight: 1080,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: false,
            hardwareConcurrency: 10,
            deviceMemory: 16,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M4, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),

        // MARK: - Mac Pro + 6K Pro Display XDR - 2 models
        MacDevicePreset(
            id: "macpro-m2ultra-24c",
            displayName: "Mac Pro (M2 Ultra) + 6K Pro Display XDR",
            category: .macPro,
            screenWidth: 3008,
            screenHeight: 1692,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 24,
            deviceMemory: 128,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2 Ultra, Unspecified Version)",
            userAgent: defaultChromiumUA
        ),
        MacDevicePreset(
            id: "macpro-m2ultra-192g",
            displayName: "Mac Pro (M2 Ultra, 192GB) + 6K Pro Display XDR",
            category: .macPro,
            screenWidth: 3008,
            screenHeight: 1692,
            availHeightOffset: 25,
            devicePixelRatio: 2.0,
            colorGamut: .p3,
            supportsHDR: true,
            hardwareConcurrency: 24,
            deviceMemory: 192,
            webglVendor: "Google Inc. (Apple)",
            webglRenderer: "ANGLE (Apple, ANGLE Metal Renderer: Apple M2 Ultra, Unspecified Version)",
            userAgent: defaultChromiumUA
        )
    ]

    static var defaultChromiumUA: String {
        VellumCEFRuntime.shared.defaultUserAgent
    }

    static var defaultSafariUA: String {
        defaultChromiumUA
    }

    static func chromiumClientHintsMetadata() -> [String: Any] {
        let fullVersion = VellumCEFRuntime.shared.chromiumVersion
        let major = fullVersion.split(separator: ".").first.map(String.init) ?? "158"
        return [
            "brands": [
                ["brand": "Chromium", "version": major],
                ["brand": "Google Chrome", "version": major],
                ["brand": "Not_A Brand", "version": "99"]
            ],
            "fullVersionList": [
                ["brand": "Chromium", "version": fullVersion],
                ["brand": "Google Chrome", "version": fullVersion],
                ["brand": "Not_A Brand", "version": "99.0.0.0"]
            ],
            "fullVersion": fullVersion,
            "platform": "macOS",
            "platformVersion": "15.0.0",
            "architecture": "arm",
            "model": "",
            "mobile": false,
            "bitness": "64"
        ]
    }

    static func preset(withId id: String) -> MacDevicePreset? {
        allPresets.first { $0.id == id }
    }

    static func defaultPreset(for spaceId: UUID) -> MacDevicePreset {
        let bytes = withUnsafeBytes(of: spaceId.uuid) { Array($0) }
        let hash = bytes.reduce(0) { ($0 &* 31) &+ Int($1) }
        let index = abs(hash) % allPresets.count
        return allPresets[index]
    }
}
