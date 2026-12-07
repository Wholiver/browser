import Darwin
import Foundation

final class AgentBridgeServer {
    static let shared = AgentBridgeServer()

    static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Vellum", isDirectory: true)
    }

    static var socketURL: URL {
        appSupportDirectory.appendingPathComponent("agent.sock")
    }

    private let queue = DispatchQueue(label: "com.vellumbrowser.agent.bridge", qos: .userInitiated)
    private var udsFD: Int32 = -1
    private var udsAcceptSource: DispatchSourceRead?
    private var didPrecompileRuntime: Bool = false
    private(set) var isRunning: Bool = false

    private init() {}

    func startIfEnabled() {
        guard SettingsStore.shared.agentInterfaceEnabled else {
            stop()
            return
        }
        start()
    }

    func start() {
        queue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    // MARK: - Private Lifecycle

    private func startOnQueue() {
        stopOnQueue()
        startUDSListener()
        isRunning = udsFD >= 0
        refreshInstalledCLISymlinkIfNeeded()
    }

    private func stopOnQueue() {
        let fd = udsFD
        udsFD = -1
        if let source = udsAcceptSource {
            udsAcceptSource = nil
            source.cancel()
        } else if fd >= 0 {
            close(fd)
        }
        unlink(Self.socketURL.path)
        isRunning = false
    }

    private func ensureAppSupportDirectory() {
        let dir = Self.appSupportDirectory
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// Silently keeps an already-installed `~/.local/bin/vellum-agent` symlink pointing
    /// to the current Vellum.app bundle (e.g., if the user moved Vellum.app to /Applications).
    private func refreshInstalledCLISymlinkIfNeeded() {
        let helperURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/vellum-agent")
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: helperURL.path) else { return }

        let linkURL = fm.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/vellum-agent")
        guard let existingDest = try? fm.destinationOfSymbolicLink(atPath: linkURL.path) else {
            return
        }
        guard existingDest != helperURL.path,
              existingDest.hasSuffix("/Contents/Helpers/vellum-agent")
        else {
            return
        }
        try? fm.removeItem(at: linkURL)
        try? fm.createSymbolicLink(at: linkURL, withDestinationURL: helperURL)
    }

    // MARK: - Unix Domain Socket (0600, NDJSON)

    private func startUDSListener() {
        ensureAppSupportDirectory()
        let path = Self.socketURL.path
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.utf8.count < maxLen else {
            close(fd)
            return
        }
        _ = withUnsafeMutablePointer(to: &addr.sun_path.0) { ptr in
            path.withCString { cstr in
                strncpy(ptr, cstr, maxLen - 1)
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            close(fd)
            return
        }
        chmod(path, 0o600)

        guard listen(fd, 32) == 0 else {
            close(fd)
            return
        }

        udsFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptUDSConnections()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        udsAcceptSource = source
    }

    private func acceptUDSConnections() {
        while udsFD >= 0 {
            let clientFD = accept(udsFD, nil, nil)
            if clientFD < 0 {
                break
            }
            if !didPrecompileRuntime {
                didPrecompileRuntime = true
                Task { @MainActor in
                    AgentRuntimeScriptStore.precompile()
                }
            }
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(clientFD, F_SETFL, O_NONBLOCK)
            handleUDSClient(fd: clientFD)
        }
    }

    private func handleUDSClient(fd: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        var isClosed = false
        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let cleanup: () -> Void = {
            guard !isClosed else { return }
            isClosed = true
            readSource.cancel()
        }
        readSource.setCancelHandler {
            close(fd)
        }
        readSource.setEventHandler { [weak self] in
            guard let self, !isClosed else {
                cleanup()
                return
            }
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 {
                if n == 0 || (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                    cleanup()
                }
                return
            }
            buffer.append(chunk, count: n)
            while let newlineIdx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newlineIdx)
                buffer.removeSubrange(buffer.startIndex...newlineIdx)
                guard !lineData.isEmpty else { continue }
                self.processFrame(lineData) { responseData in
                    guard let responseData else { return }
                    self.queue.async {
                        guard !isClosed else { return }
                        var out = responseData
                        out.append(0x0A)
                        if !Self.writeAll(fd: fd, data: out) {
                            cleanup()
                        }
                    }
                }
            }
        }
        readSource.resume()
    }

    private static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var totalWritten = 0
            while totalWritten < raw.count {
                let n = Darwin.write(fd, base.advanced(by: totalWritten), raw.count - totalWritten)
                if n > 0 {
                    totalWritten += n
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let pollRes = poll(&pfd, 1, 2000)
                    if pollRes <= 0 { return false }
                } else {
                    return false
                }
            }
            return true
        }
    }

    // MARK: - Frame Dispatch

    private func processFrame(_ data: Data, completion: @escaping (Data?) -> Void) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let err = AgentError(code: .invalidParams, message: "Invalid JSON payload").toPayload()
            completion(try? JSONSerialization.data(withJSONObject: err))
            return
        }

        let isMCP = (obj["jsonrpc"] as? String == "2.0") && isMCPMethod(obj["method"] as? String)

        Task { @MainActor in
            let responseDict: [String: Any]?
            if isMCP {
                responseDict = await AgentMCPHandler.shared.handleJSONRPC(obj)
            } else {
                let method = (obj["method"] as? String) ?? ""
                let params = (obj["params"] as? [String: Any]) ?? [:]
                responseDict = await AgentBrowserCoordinator.shared.handleRPC(method: method, params: params)
            }
            guard let responseDict else {
                completion(nil)
                return
            }
            let outData = try? JSONSerialization.data(withJSONObject: responseDict)
            completion(outData)
        }
    }

    private func isMCPMethod(_ method: String?) -> Bool {
        guard let method else { return false }
        return method == "initialize"
            || method == "ping"
            || method == "tools/list"
            || method == "tools/call"
            || method.hasPrefix("notifications/")
    }
}
