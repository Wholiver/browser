import AppKit
import Foundation
import Network

final class SingBoxManager {
    static let shared = SingBoxManager()

    private struct RunningInstance {
        let generation: UInt64
        let process: Process
        let port: Int
        let configURL: URL
        let binding: SpaceProxyBinding
        let configFingerprint: Data
        let savedProxies: [SavedProxyProfile]
        let physicalInterface: String?
    }

    private let lock = NSLock()
    private var instances: [UUID: RunningInstance] = [:]
    private var nextGeneration: UInt64 = 1
    private var restartHistory: [UUID: [CFAbsoluteTime]] = [:]
    private var isTerminatingApp = false
    private var didCleanupOrphans = false
    private let spawnQueue = DispatchQueue(label: "com.vellumbrowser.singbox-spawn", qos: .userInitiated)
    private let pathMonitor = NWPathMonitor()
    private let pathMonitorQueue = DispatchQueue(label: "com.vellumbrowser.singbox-netmon", qos: .utility)

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appWillTerminate),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            self?.reconcileRunningInstances(reason: "networkChanged")
        }
        pathMonitor.start(queue: pathMonitorQueue)
    }

    /// Safely cleans up ONLY truly orphaned sing-box processes (parent PID dead or ppid == 1).
    /// Never kills sing-box processes owned by another live Vellum instance (e.g. concurrent Debug/Release/XCTest).
    private func cleanupOrphanedProcessesIfNeeded() {
        lock.lock()
        if didCleanupOrphans {
            lock.unlock()
            return
        }
        didCleanupOrphans = true
        lock.unlock()

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,ppid=,args="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return }
        let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard let output = String(data: outputData, encoding: .utf8) else { return }

        let myPID = getpid()
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.contains("vellum-singbox/") else { continue }
            let parts = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 3,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]),
                  pid != myPID
            else { continue }

            let args = String(parts[2])
            var shouldKill = false
            if let range = args.range(of: "vellum-singbox/pid-") {
                let tail = args[range.upperBound...]
                if let dash = tail.firstIndex(of: "-"), let ownerPID = Int32(tail[..<dash]) {
                    if ownerPID != myPID {
                        let ownerAlive = (Darwin.kill(ownerPID, 0) == 0) || (errno != ESRCH)
                        shouldKill = !ownerAlive
                    }
                }
            } else if ppid == 1 {
                // Legacy config filename with no live parent process
                shouldKill = true
            }

            if shouldKill {
                Darwin.kill(pid, SIGTERM)
            }
        }
    }

    @objc private func appWillTerminate() {
        lock.lock()
        isTerminatingApp = true
        lock.unlock()
        pathMonitor.cancel()
        stopAll()
    }

    @objc private func systemDidWake() {
        reconcileRunningInstances(reason: "wake")
    }

    private func reconcileRunningInstances(reason: String) {
        spawnQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let snapshot = self.instances
            let terminating = self.isTerminatingApp
            self.lock.unlock()
            guard !terminating, !snapshot.isEmpty else { return }

            for (spaceId, instance) in snapshot {
                let latestProxies = SettingsStore.shared.savedProxies
                let expectedIface: String?
                if case .direct(let bypass) = instance.binding, bypass {
                    expectedIface = self.activePhysicalInterface()
                } else {
                    expectedIface = nil
                }

                let isAlive = instance.process.isRunning && self.canConnectLoopback(port: instance.port)
                let ifaceChanged = expectedIface != instance.physicalInterface
                let needsRestart = !isAlive || ifaceChanged
                if needsRestart {
                    if let newPort = self.ensureProxyPort(
                        for: spaceId,
                        binding: instance.binding,
                        savedProxies: latestProxies,
                        preferredPort: instance.port,
                        forceRestart: true
                    ) {
                        self.postRestartNotification(spaceId: spaceId, port: newPort)
                    } else {
                        self.postRestartNotification(spaceId: spaceId, port: nil)
                    }
                }
            }
        }
    }

    private func postRestartNotification(spaceId: UUID, port: Int?) {
        var info: [String: Any] = ["spaceId": spaceId]
        if let port {
            info["port"] = port
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .singBoxDidRestart, object: nil, userInfo: info)
        }
    }

    var binaryURL: URL? {
        if let url = Bundle.main.url(forResource: "sing-box", withExtension: nil, subdirectory: "bin") {
            return url
        }
        if let url = Bundle.main.url(forResource: "sing-box", withExtension: nil, subdirectory: "Resources/bin") {
            return url
        }
        return Bundle.main.url(forResource: "sing-box", withExtension: nil)
    }

    // MARK: - Per-Workspace Lifecycle

    func runningPortIfMatching(
        for spaceId: UUID,
        binding: SpaceProxyBinding,
        savedProxies: [SavedProxyProfile]? = nil
    ) -> Int? {
        let physicalIface: String?
        if case .direct(let bypass) = binding, bypass {
            physicalIface = activePhysicalInterface()
        } else {
            physicalIface = nil
        }

        lock.lock()
        let existing = instances[spaceId]
        lock.unlock()

        guard let existing,
              existing.process.isRunning,
              existing.binding == binding,
              existing.physicalInterface == physicalIface
        else {
            return nil
        }

        if let savedProxies,
           let expectedFingerprint = try? SingBoxConfigBuilder.buildConfigData(
               listenPort: 0,
               binding: binding,
               savedProxies: savedProxies,
               physicalInterface: physicalIface
           ),
           existing.configFingerprint != expectedFingerprint
        {
            return nil
        }

        guard canConnectLoopback(port: existing.port) else {
            return nil
        }
        return existing.port
    }

    func ensureProxyPortAsync(
        for spaceId: UUID,
        binding: SpaceProxyBinding,
        savedProxies: [SavedProxyProfile],
        completion: @escaping (Int?) -> Void
    ) {
        if let port = runningPortIfMatching(for: spaceId, binding: binding, savedProxies: savedProxies) {
            completion(port)
            return
        }

        spawnQueue.async { [weak self] in
            let port = self?.ensureProxyPort(
                for: spaceId,
                binding: binding,
                savedProxies: savedProxies
            )
            completion(port)
        }
    }

    func ensureProxyPort(
        for spaceId: UUID,
        binding: SpaceProxyBinding,
        savedProxies: [SavedProxyProfile],
        preferredPort: Int? = nil,
        forceRestart: Bool = false
    ) -> Int? {
        guard binding.requiresSingBox else {
            stopInstance(for: spaceId)
            return nil
        }

        cleanupOrphanedProcessesIfNeeded()

        if !forceRestart,
           let existingPort = runningPortIfMatching(for: spaceId, binding: binding, savedProxies: savedProxies)
        {
            return existingPort
        }

        stopInstance(for: spaceId)

        guard let binURL = binaryURL,
              let port = allocatePort(preferring: preferredPort)
        else {
            return nil
        }

        let physicalIface: String?
        if case .direct(let bypass) = binding, bypass {
            physicalIface = activePhysicalInterface()
        } else {
            physicalIface = nil
        }

        do {
            let fingerprint = try SingBoxConfigBuilder.buildConfigData(
                listenPort: 0,
                binding: binding,
                savedProxies: savedProxies,
                physicalInterface: physicalIface
            )
            let configData = try SingBoxConfigBuilder.buildConfigData(
                listenPort: port,
                binding: binding,
                savedProxies: savedProxies,
                physicalInterface: physicalIface
            )
            let configDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("vellum-singbox", isDirectory: true)
            try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            let configURL = configDir.appendingPathComponent("pid-\(getpid())-\(spaceId.uuidString).json")
            try configData.write(to: configURL, options: .atomic)

            let process = Process()
            process.executableURL = binURL
            process.arguments = ["run", "-c", configURL.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice

            lock.lock()
            let generation = nextGeneration
            nextGeneration += 1
            lock.unlock()

            process.terminationHandler = { [weak self] _ in
                self?.handleUnexpectedTermination(spaceId: spaceId, generation: generation)
            }

            try process.run()

            // Actively probe loopback readiness instead of a blind fixed sleep (typically ready in 10-25ms)
            let isReady = waitForLoopbackPortReady(port: port, process: process, timeout: 1.2)

            guard isReady, process.isRunning else {
                process.terminationHandler = nil
                if process.isRunning {
                    process.terminate()
                }
                try? FileManager.default.removeItem(at: configURL)
                return nil
            }

            lock.lock()
            instances[spaceId] = RunningInstance(
                generation: generation,
                process: process,
                port: port,
                configURL: configURL,
                binding: binding,
                configFingerprint: fingerprint,
                savedProxies: savedProxies,
                physicalInterface: physicalIface
            )
            lock.unlock()

            return port
        } catch {
            return nil
        }
    }

    private func handleUnexpectedTermination(spaceId: UUID, generation: UInt64) {
        lock.lock()
        guard !isTerminatingApp,
              let current = instances[spaceId],
              current.generation == generation
        else {
            lock.unlock()
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        var recent = (restartHistory[spaceId] ?? []).filter { now - $0 < 60.0 }
        if recent.count >= 5 {
            instances.removeValue(forKey: spaceId)
            restartHistory[spaceId] = recent
            lock.unlock()
            postRestartNotification(spaceId: spaceId, port: nil)
            return
        }
        recent.append(now)
        restartHistory[spaceId] = recent
        let binding = current.binding
        let preferredPort = current.port
        lock.unlock()

        spawnQueue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillSame = !self.isTerminatingApp && self.instances[spaceId]?.generation == generation
            self.lock.unlock()
            guard stillSame else { return }

            let latestProxies = SettingsStore.shared.savedProxies
            if let newPort = self.ensureProxyPort(
                for: spaceId,
                binding: binding,
                savedProxies: latestProxies,
                preferredPort: preferredPort,
                forceRestart: true
            ) {
                self.postRestartNotification(spaceId: spaceId, port: newPort)
            } else {
                self.postRestartNotification(spaceId: spaceId, port: nil)
            }
        }
    }

    private func waitForLoopbackPortReady(port: Int, process: Process, timeout: TimeInterval) -> Bool {
        let deadline = CFAbsoluteTimeGetCurrent() + timeout
        while CFAbsoluteTimeGetCurrent() < deadline {
            if !process.isRunning { return false }
            if canConnectLoopback(port: port) { return true }
            usleep(10_000) // 10ms
        }
        return process.isRunning && canConnectLoopback(port: port)
    }

    private func canConnectLoopback(port: Int) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    func stopInstance(for spaceId: UUID) {
        lock.lock()
        let instance = instances.removeValue(forKey: spaceId)
        lock.unlock()

        guard let instance else { return }
        instance.process.terminationHandler = nil
        if instance.process.isRunning {
            instance.process.terminate()
        }
        try? FileManager.default.removeItem(at: instance.configURL)
    }

    func stopAll() {
        lock.lock()
        let all = instances
        instances.removeAll()
        lock.unlock()

        for (_, instance) in all {
            instance.process.terminationHandler = nil
            if instance.process.isRunning {
                instance.process.terminate()
            }
            try? FileManager.default.removeItem(at: instance.configURL)
        }
    }

    // MARK: - Latency & Exit IP Testing

    func testHTTPSLatency(
        for node: ProxyNode,
        timeout: TimeInterval = 8.0
    ) async -> Int? {
        guard let binURL = binaryURL,
              let port = allocateFreePort()
        else { return nil }

        let tempId = UUID()
        let configDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vellum-singbox-test", isDirectory: true)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let configURL = configDir.appendingPathComponent("\(tempId.uuidString).json")

        let process = Process()
        defer {
            if process.isRunning { process.terminate() }
            try? FileManager.default.removeItem(at: configURL)
        }

        do {
            let configData = try SingBoxConfigBuilder.buildConfigData(
                listenPort: port,
                binding: .node(node),
                savedProxies: [],
                physicalInterface: nil
            )
            try configData.write(to: configURL, options: .atomic)

            process.executableURL = binURL
            process.arguments = ["run", "-c", configURL.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()

            try await Task.sleep(nanoseconds: 180_000_000)
            if Task.isCancelled { return nil }

            let session = makeSOCKS5Session(port: port, timeout: timeout)
            guard let url = URL(string: "https://cp.cloudflare.com/generate_204") else { return nil }

            let start = CFAbsoluteTimeGetCurrent()
            let (_, response) = try await session.data(from: url)
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)

            if let http = response as? HTTPURLResponse, (200 ..< 400).contains(http.statusCode) {
                return max(1, elapsedMs)
            }
            return nil
        } catch {
            return nil
        }
    }

    func testConnection(
        for binding: SpaceProxyBinding,
        savedProxies: [SavedProxyProfile],
        timeout: TimeInterval = 10.0
    ) async -> ProxyConnectionTestResult? {
        let session: URLSession
        var tempProcess: Process?
        var tempConfigURL: URL?

        defer {
            if let p = tempProcess, p.isRunning { p.terminate() }
            if let u = tempConfigURL { try? FileManager.default.removeItem(at: u) }
        }

        if binding.requiresSingBox {
            guard let binURL = binaryURL,
                  let port = allocateFreePort()
            else { return nil }

            let physicalIface: String?
            if case .direct(let bypass) = binding, bypass {
                physicalIface = activePhysicalInterface()
            } else {
                physicalIface = nil
            }

            let configDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("vellum-singbox-test", isDirectory: true)
            try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            let configURL = configDir.appendingPathComponent("probe-\(UUID().uuidString).json")
            tempConfigURL = configURL

            do {
                let data = try SingBoxConfigBuilder.buildConfigData(
                    listenPort: port,
                    binding: binding,
                    savedProxies: savedProxies,
                    physicalInterface: physicalIface
                )
                try data.write(to: configURL, options: .atomic)

                let process = Process()
                process.executableURL = binURL
                process.arguments = ["run", "-c", configURL.path]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                tempProcess = process

                try await Task.sleep(nanoseconds: 450_000_000)
                session = makeSOCKS5Session(port: port, timeout: timeout)
            } catch {
                return nil
            }
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = timeout
            if case .direct = binding {
                cfg.connectionProxyDictionary = [:]
            }
            session = URLSession(configuration: cfg)
        }

        guard let url = URL(string: "https://ipwho.is/") else { return nil }
        let start = CFAbsoluteTimeGetCurrent()
        do {
            let (data, response) = try await session.data(from: url)
            let latencyMs = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ip = json["ip"] as? String
            else { return nil }

            let countryCode = json["country_code"] as? String
            let tzDict = json["timezone"] as? [String: Any]
            let timezone = tzDict?["id"] as? String
            return ProxyConnectionTestResult(
                exitIP: ip,
                countryCode: countryCode,
                timezone: timezone,
                latencyMs: latencyMs
            )
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    private func makeSOCKS5Session(port: Int, timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.connectionProxyDictionary = [
            kCFNetworkProxiesSOCKSEnable as String: 1,
            kCFNetworkProxiesSOCKSProxy as String: "127.0.0.1",
            kCFNetworkProxiesSOCKSPort as String: port
        ]
        return URLSession(configuration: config)
    }

    func activePhysicalInterface() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var ipv4Candidates: Set<String> = []
        var ipv6Candidates: Set<String> = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp, !isLoopback, let addr = current.pointee.ifa_addr {
                let name = String(cString: current.pointee.ifa_name)
                if name.hasPrefix("en") {
                    let family = Int32(addr.pointee.sa_family)
                    if family == AF_INET {
                        let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                        let ip = UInt32(bigEndian: sin.sin_addr.s_addr)
                        let firstOctet = (ip >> 24) & 0xFF
                        let secondOctet = (ip >> 16) & 0xFF
                        let isUsableIPv4 = ip != 0
                            && firstOctet != 127
                            && !(firstOctet == 169 && secondOctet == 254)
                        if isUsableIPv4 {
                            ipv4Candidates.insert(name)
                        }
                    } else if family == AF_INET6 {
                        let sin6 = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                        let bytes = withUnsafeBytes(of: sin6.sin6_addr) { Array($0) }
                        if bytes.count == 16 {
                            let isUnspecified = bytes.allSatisfy { $0 == 0 }
                            let isLoopbackV6 = bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
                            let isLinkLocalV6 = bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80
                            let isMulticastV6 = bytes[0] == 0xFF
                            if !isUnspecified, !isLoopbackV6, !isLinkLocalV6, !isMulticastV6 {
                                ipv6Candidates.insert(name)
                            }
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return ipv4Candidates.sorted().first ?? ipv6Candidates.sorted().first
    }

    private func allocatePort(preferring preferredPort: Int?) -> Int? {
        if let preferredPort, preferredPort > 1024, preferredPort < 65535 {
            if isPortBindable(preferredPort) {
                return preferredPort
            }
        }
        return allocateFreePort()
    }

    private func isPortBindable(_ port: Int) -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }

        var reuse: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return bindResult == 0
    }

    private func allocateFreePort() -> Int? {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return nil }
        defer { close(sock) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }

        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(sock, $0, &len)
            }
        }
        guard nameResult == 0 else { return nil }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}
